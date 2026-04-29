//
//  AppViewModel+Connection.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI
import os

private let logger = Logger.connection

extension AppViewModel {

    // MARK: - Connection Management

    var canConnectSelectedServer: Bool {
        connectionIssue(for: hostConfig) == nil
    }

    func connectionIssue(for config: HostConfig) -> String? {
        let normalizedHost = ServerInputNormalizer.host(config.hostname)
        if normalizedHost.isEmpty {
            return "Server host is missing. Update it in Settings."
        }

        let normalizedUsername = ServerInputNormalizer.username(config.username)
        if normalizedUsername.isEmpty {
            return "Server username is missing. Update it in Settings."
        }

        let normalizedPort = ServerInputNormalizer.clampedPort(config.port)
        if normalizedPort != config.port {
            return "Server port is invalid. Update it in Settings."
        }

        switch config.authMethod {
        case .none:
            return "Add credentials in Settings before connecting."
        case .password(let keychainID), .keyData(let keychainID):
            let secretID = keychainID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AppCredentialStore.live.hasSecret(id: secretID) else {
                return "Saved credentials are missing. Re-enter them in Settings."
            }
        case .keyFile(let path):
            let keyPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if keyPath.isEmpty {
                return "SSH key reference is missing. Re-import it in Settings."
            }
        }

        return nil
    }

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false) async {
        let target = hostConfig
        monitorSession.bind(to: target)
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        isManuallyDisconnected = false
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

        if let issue = connectionIssue(for: target) {
            resetConnectionState(preservingPrefetch: preservePrefetch)
            connectionState = .error(message: issue)
            return
        }

        resetConnectionState(preservingPrefetch: preservePrefetch)
        servicesError = nil
        connectionState = assumeConnected ? .connected : .connecting

        let primeResult = await primeConnection(for: target)
        guard selectedServerID == target.id else { return }

        switch primeResult {
        case .success:
            connectionState = .connected
            monitorSession.markConnected()
            if !assumeConnected {
                hasConnectedOnce = true
            }
            seedInitialSnapshotIfNeeded(for: target)
            seedServicesIfNeeded(for: target)
            seedPublicIPIfNeeded(for: target)
            pollTask = Task { await self.pollLoop() }
            startHeartbeat()
            Task { await self.sshClient.prewarmChannels(for: target) }
        case .failure(let error):
            connectionState = .error(message: displayErrorMessage(error))
            if !isManuallyDisconnected {
                if let sshError = error as? SSHError {
                    switch sshError {
                    case .authenticationFailed, .hostKeyMismatch, .hostKeyNotTrusted:
                        break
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
        monitorSession.markDisconnected()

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
            pollingService.reset()
            lastFastPollDate = nil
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
                        previousNetDevRaw: self.pollingService.previousNetDevRaw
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
                    self.featurePollCoordinator.recordSuccess(.services, at: self.lastServicesUpdated ?? .now)
                }
            } catch {
                await MainActor.run {
                    guard self.selectedServerID == config.id else { return }
                    self.servicesError = error.localizedDescription
                    self.lastServicesUpdated = Date()
                    self.featurePollCoordinator.recordError(
                        .services,
                        message: error.localizedDescription,
                        at: self.lastServicesUpdated ?? .now
                    )
                }
            }
        }
    }

    func seedPublicIPIfNeeded(for config: HostConfig) {
        guard pollingService.lastPublicIPUpdated == nil, publicIPTask == nil else { return }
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
                self.pollingService.lastPublicIPUpdated = Date()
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
        featurePollCoordinator.cancelAll()
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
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

        if let issue = connectionIssue(for: target) {
            connectionState = .error(message: issue)
            return
        }

        isReconnecting = true
        reconnectTask = Task {
            while !Task.isCancelled,
                !isManuallyDisconnected,
                reconnectAttempt < maxReconnectAttempts,
                selectedServerID == target.id
            {
                if let issue = connectionIssue(for: target) {
                    connectionState = .error(message: issue)
                    break
                }

                reconnectAttempt += 1
                let base = min(pow(2.0, Double(reconnectAttempt)), 60.0)
                let jitter = Double.random(in: -0.2...0.2) * base
                let delay = base + jitter
                connectionState = .error(message: "Reconnecting in \(Int(delay))s...")

                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if isManuallyDisconnected || selectedServerID != target.id { break }

                connectionState = .connecting

                do {
                    await sshClient.disconnect(server: target)
                    _ = try await sshClient.executeDirect(
                        on: target,
                        rawCommand: "echo ok",
                        timeout: 10
                    )
                    guard selectedServerID == target.id else {
                        break
                    }
                    consecutiveFailures = 0
                    reconnectAttempt = 0
                    isReconnecting = false
                    connectionState = .connected
                    reconnectTask = nil

                    seedInitialSnapshotIfNeeded(for: target)
                    seedServicesIfNeeded(for: target)
                    seedPublicIPIfNeeded(for: target)
                    if pollTask == nil {
                        pollTask = Task { await self.pollLoop() }
                    }
                    startHeartbeat()
                    Task { await self.sshClient.prewarmChannels(for: target) }
                    return
                } catch {
                    // Retry loop continues.
                }
            }

            isReconnecting = false
            reconnectTask = nil
            if !isManuallyDisconnected, selectedServerID == target.id {
                connectionState = .error(message: "Connection lost. Tap to reconnect.")
            }
        }
    }

}
