//
//  AppViewModel+Connection.swift
//  Nodex
//

import Foundation
import SwiftData
import SwiftUI
import os

private let logger = Logger(subsystem: "dev.nodex", category: "connection")

extension AppViewModel {

    // MARK: - Connection Management

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false) async {
        let target = hostConfig
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        isManuallyDisconnected = false
        // Restore persisted journalUseRoot from stored config
        journalUseRoot = target.journalUseRoot
        if pollTask != nil {
            if connectionState == .connected {
                return
            }
            cancelAllTasks()
        }
        if connectionState != .connected {
            await sshClient.disconnect(server: target)
        }

        if isDemoMode {
            connectionState = .connected
            pollTask = Task { await self.pollLoop() }
            return
        }

        resetConnectionState(preservingPrefetch: preservePrefetch)
        servicesError = nil
        if assumeConnected {
            connectionState = .connected
        } else {
            connectionState = .connecting
        }

        let primeResult = await primeConnection(for: target)
        guard selectedServerID == target.id else { return }

        switch primeResult {
        case .success:
            connectionState = .connected
            if !assumeConnected {
                hasConnectedOnce = true
            }
            seedInitialSnapshotIfNeeded(for: target)
            seedServicesIfNeeded(for: target)
            seedPublicIPIfNeeded(for: target)
            pollTask = Task { await self.pollLoop() }
            startHeartbeat()
            // Pre-warm fast+ops channels in parallel so first poll has no cold-start delay.
            Task { await self.sshClient.prewarmChannels(for: target) }
        case .failure(let error):
            connectionState = .error(message: displayErrorMessage(error))
            if !isManuallyDisconnected {
                // Determine if this is an error we should retry from (e.g. connection timeout)
                // or if it's terminal (e.g. wrong password).
                if let sshError = error as? SSHError {
                    switch sshError {
                    case .authenticationFailed, .hostKeyMismatch, .hostKeyNotTrusted:
                        break // Terminal/User intervention needed
                    default:
                        await reconnectWithBackoff()
                    }
                } else {
                    await reconnectWithBackoff()
                }
            }
        }
        if !distroDetectionAttempted {
            distroDetectionAttempted = true
            Task { await self.detectAndUpdateDistro() }
        }
    }

    func disconnect(markManual: Bool = true, preservePrefetch: Bool = false) {
        let target = hostConfig
        isManuallyDisconnected = markManual
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        BackgroundSessionKeeper.shared.end()
        cancelAllTasks()
        if !preservePrefetch {
            resetLiveData()
        }
        resetConnectionState(preservingPrefetch: preservePrefetch)
        connectionState = .disconnected

        Task {
            await stopNetworkStreaming()
            await sshClient.disconnect(server: target)
        }
    }

    func retryConnection() async {
        cancelAllTasks()
        await connect()
    }

    func resetConnectionState(preservingPrefetch: Bool = false) {
        consecutiveFailures = 0
        reconnectAttempt = 0
        isReconnecting = false
        latencyHistory = []
        connectionQuality = .unknown
        if !preservingPrefetch {
            hasConnectedOnce = false
            previousCPUSummary = nil
            previousNetDevRaw = nil
            previousDiskstatsRaw = nil
            lastFastPollDate = nil
            lastSlowPollDate = nil
            capabilities = nil
            capabilitiesReady = false
            capabilityDetectionError = nil
        }
    }

    func primeConnection(for config: HostConfig) async -> Result<Void, Error> {
        do {
            _ = try await sshClient.executeDirect(on: config, rawCommand: "echo ok", timeout: 12)
            Task {
                _ = try? await self.sshClient.execute(
                    on: config, rawCommand: "echo ok", timeout: 12, channel: .fast)
            }
            Task {
                _ = try? await self.sshClient.execute(
                    on: config, rawCommand: "echo ok", timeout: 12, channel: .ops)
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func seedInitialSnapshotIfNeeded(for config: HostConfig) {
        guard seedTask == nil, lastUpdated == nil else { return }
        seedTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fastStart = Date()
                let (snapshot, cpuSummary, tempReading, _, diskstatsRaw, netDevRaw) =
                    try await self.monitoringService.fetchFastPollDirect(
                        host: config,
                        previousCPUSummary: self.previousCPUSummary,
                        previousNetDevRaw: self.previousNetDevRaw
                    )
                guard self.selectedServerID == config.id else { return }
                await self.applyFastPollResult(
                    snapshot: snapshot,
                    cpuSummary: cpuSummary,
                    tempReading: tempReading,
                    diskstatsRaw: diskstatsRaw,
                    netDevRaw: netDevRaw,
                    fastStart: fastStart
                )
            } catch {
                // Best-effort; poll loop will retry.
            }
            await MainActor.run {
                self.seedTask = nil
            }
        }
    }

    func seedServicesIfNeeded(for config: HostConfig) {
        guard services.isEmpty, servicesSeedTask == nil else { return }
        servicesSeedTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.servicesSeedTask = nil
                }
            }
            do {
                let result = try await self.monitoringService.fetchServicesDirect(host: config)
                await MainActor.run {
                    guard self.selectedServerID == config.id else { return }
                    self.services = result
                    self.servicesError = nil
                    self.lastServicesUpdated = Date()
                }
            } catch {
                await MainActor.run {
                    guard self.selectedServerID == config.id else { return }
                    self.servicesError = error.localizedDescription
                    self.lastServicesUpdated = Date()
                }
            }
        }
    }

    func seedPublicIPIfNeeded(for config: HostConfig) {
        guard lastPublicIPUpdated == nil, publicIPTask == nil else { return }
        guard config.publicIPEnabled else {
            publicIP = nil
            return
        }
        publicIPTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.publicIPTask = nil
                }
            }
            let ip: String?
            do {
                ip = try await self.monitoringService.fetchPublicIPDirect(host: config)
            } catch {
                logger.info("Public IP fetch unavailable: \(error.localizedDescription)")
                ip = nil
            }
            await MainActor.run {
                guard self.selectedServerID == config.id else { return }
                self.publicIP = ip
                self.lastPublicIPUpdated = Date()
            }
        }
    }

    func cancelAllTasks() {
        pollTask?.cancel()
        pollTask = nil
        inFlightPollOnceTask?.cancel()
        inFlightPollOnceTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        servicesPollTask?.cancel()
        servicesPollTask = nil
        alertsPollTask?.cancel()
        alertsPollTask = nil
        dockerPollTask?.cancel()
        dockerPollTask = nil
        seedTask?.cancel()
        seedTask = nil
        servicesSeedTask?.cancel()
        servicesSeedTask = nil
        publicIPTask?.cancel()
        publicIPTask = nil
        if networkStreamTask != nil {
            Task { await self.stopNetworkStreaming() }
        }
    }

    // MARK: - Reconnection

    func reconnectWithBackoff() async {
        guard !isManuallyDisconnected, reconnectTask == nil else { return }
        let target = hostConfig

        isReconnecting = true
        reconnectTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected
                && reconnectAttempt < maxReconnectAttempts
            {
                reconnectAttempt += 1
                let base = min(pow(2.0, Double(reconnectAttempt)), 60.0)
                let jitter = Double.random(in: -0.2...0.2) * base
                let delay = base + jitter
                connectionState = .error(message: "Reconnecting in \(Int(delay))s...")

                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if isManuallyDisconnected { break }

                connectionState = .connecting

                do {
                    await sshClient.disconnect(server: target)
                    // Test connection
                    _ = try await sshClient.executeDirect(
                        on: hostConfig, rawCommand: "echo ok", timeout: 10)
                    // Success
                    consecutiveFailures = 0
                    reconnectAttempt = 0
                    isReconnecting = false
                    connectionState = .connected
                    reconnectTask = nil

                    if pollTask == nil {
                        pollTask = Task { await self.pollLoop() }
                    }
                    return
                } catch {
                    // Retry
                }
            }

            isReconnecting = false
            reconnectTask = nil
            if !isManuallyDisconnected {
                connectionState = .error(message: "Connection lost. Tap to reconnect.")
            }
        }
    }

}
