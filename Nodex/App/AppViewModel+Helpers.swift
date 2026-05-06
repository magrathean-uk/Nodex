//
//  AppViewModel+Helpers.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI
import os

private let logger = Logger.lifecycle

extension AppViewModel {
    private static let backgroundGraceSeconds: TimeInterval = 45

    func sceneDidBecomeActive() {
        isSceneActive = true
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        BackgroundSessionKeeper.shared.end()

        guard !isManuallyDisconnected, !servers.isEmpty else { return }

        if connectionState == .connected {
            if pollTask == nil {
                pollTask = Task { await self.pollLoop() }
            }
            if heartbeatTask == nil {
                startHeartbeat()
            }
            return
        }

        guard autoConnect, canConnectSelectedServer else { return }
        Task { await self.connect(assumeConnected: hasConnectedOnce, preservePrefetch: hasConnectedOnce) }
    }

    func sceneDidEnterBackground() {
        isSceneActive = false
        guard !isManuallyDisconnected, connectionState == .connected else { return }

        cancelAllTasks()

        backgroundDisconnectTask?.cancel()
        BackgroundSessionKeeper.shared.begin { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                if !self.isSceneActive {
                    self.disconnect(markManual: false, preservePrefetch: true)
                }
            }
        }

        backgroundDisconnectTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(Self.backgroundGraceSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if !self.isSceneActive {
                self.disconnect(markManual: false, preservePrefetch: true)
            }
            BackgroundSessionKeeper.shared.end()
        }
    }

    // MARK: - Helpers & Data Management

    func addServer(_ server: HostConfig) {
        if isDemoMode && server.id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        serverStore.add(server)
        servers = serverStore.servers
        selectServer(server.id)
    }

    func selectServer(_ id: UUID) {
        if isDemoMode && id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if selectedServerID != id {
            disconnect()
            selectedServerID = id
            serverStore.save()
        }
    }

    func switchServerAndReconnect(_ id: UUID) async {
        guard selectedServerID != id else {
            if connectionState != .connected {
                await connect()
            }
            return
        }
        selectServer(id)
        await connect()
    }

    func updateServer(_ server: HostConfig) {
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            let previous = servers[idx]
            serverStore.update(server)
            servers = serverStore.servers
            guard server.id == selectedServerID else { return }

            if previous.publicIPEnabled != server.publicIPEnabled {
                publicIP = nil
                pollingService.lastPublicIPUpdated = nil
                pollingService.lastSlowPollDate = nil
            }

            let requiresReconnect =
                previous.hostname != server.hostname
                || previous.port != server.port
                || previous.username != server.username
                || previous.authMethod != server.authMethod

            if requiresReconnect {
                disconnect(markManual: false, preservePrefetch: true)
                if canConnectSelectedServer {
                    Task { await self.connect(preservePrefetch: true) }
                }
            }
        }
    }

    func deleteServer(_ id: UUID) {
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        
        // Disconnect if active
        if selectedServerID == id {
            disconnect(markManual: false)
            selectedServerID = nil
        }
        
        // Remove alert history for this server
        alertHistoryByServerID.removeValue(forKey: id)
        
        serverStore.delete(id, metricsStore: metricsStore)
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
    }

    func saveServers() {
        serverStore.save()
    }

    func loadServers() {
        serverStore.load()
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
    }

    /// Called from the app entry point to inject the SwiftData context
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        serverStore.setModelContext(context)
        loadServers()
        if isDemoMode && !servers.contains(where: { $0.id == Self.demoServerConfig.id }) {
            isDemoMode = false
        }
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
    }

    func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        return serverStore.isFavorite(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        serverStore.toggleFavorite(id)
        favoriteServerIDs = serverStore.favoriteServerIDs
    }

    var serversSortedForSwitcher: [HostConfig] {
        return serverStore.serversSortedForSwitcher
    }

    func loadAutoConnect() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: userDefaultsAutoConnectKey) == nil {
            autoConnect = true
            defaults.set(true, forKey: userDefaultsAutoConnectKey)
        } else {
            autoConnect = defaults.bool(forKey: userDefaultsAutoConnectKey)
        }
    }

    func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected {
                // TCP keepalive handles OS-level probing; this just measures round-trip latency.
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                if connectionState == .connected {
                    let start = Date()
                    do {
                        _ = try await sshClient.execute(
                            on: hostConfig, rawCommand: "echo ok", timeout: 10, channel: .ops)
                        let latency = Date().timeIntervalSince(start)
                        updateConnectionQuality(latency: latency)
                    } catch {
                        // Heartbeat failed — connection quality tracking paused
                    }
                }
            }
        }
    }

    func updateConnectionQuality(latency: TimeInterval) {
        lastPingLatency = latency
        latencyHistory.append(latency)
        if latencyHistory.count > 10 { latencyHistory.removeFirst() }
        let avg = latencyHistory.reduce(0, +) / Double(latencyHistory.count)
        connectionQuality =
            avg < 0.2 ? .excellent : (avg < 0.5 ? .good : (avg < 1.0 ? .fair : .poor))
    }

    func persistMetricSnapshot(fullSnapshot: SystemSnapshot, cpuUsage: Double, now: Date = Date()) {
        guard !isDemoMode else { return }

        let memPercent =
            fullSnapshot.memory.totalBytes > 0
            ? (Double(fullSnapshot.memory.usedBytes) / Double(fullSnapshot.memory.totalBytes)) * 100
            : 0
        let rootVolume = fullSnapshot.mounts.first(where: { $0.mountPoint == "/" })
        let diskPercent =
            rootVolume.map {
                $0.totalBytes > 0 ? (Double($0.usedBytes) / Double($0.totalBytes)) * 100 : 0
            } ?? 0
        let totalRx = fullSnapshot.interfaces.reduce(Int64(0)) { partial, iface in
            partial + iface.rxTotalBytes
        }
        let totalTx = fullSnapshot.interfaces.reduce(Int64(0)) { partial, iface in
            partial + iface.txTotalBytes
        }

        let currentSnapshot = MetricPersistenceSnapshot(
            cpuUsage: cpuUsage,
            memoryUsage: memPercent,
            diskUsage: diskPercent,
            networkRxBytes: totalRx,
            networkTxBytes: totalTx
        )
        guard MetricPersistencePolicy.shouldPersist(
            now: now,
            lastPersistedAt: lastMetricPersistedAt,
            current: currentSnapshot,
            previous: lastMetricPersistenceSnapshot
        ) else { return }

        metricsStore.addRecord(
            serverId: hostConfig.id,
            cpu: cpuUsage,
            memory: memPercent,
            disk: diskPercent,
            temperature: temperatures.cpu?.currentCelsius,
            networkRx: totalRx,
            networkTx: totalTx
        )
        lastMetricPersistedAt = now
        lastMetricPersistenceSnapshot = currentSnapshot
    }

    func updateWidgetData() {
        // Implement widget sharing if needed
    }

    func appendSSHLog(_ entry: SSHLogEntry) {
        sshLogs.append(entry)
        if sshLogs.count > maxSSHLogEntries { sshLogs.removeFirst() }
    }

    nonisolated static func alertKey(for alert: AlertItem) -> String {
        let service = alert.serviceName ?? "system"
        return "\(service)|\(alert.category.rawValue)|\(alert.message)"
    }

    nonisolated static func maxSeverity(_ lhs: AlertSeverity, _ rhs: AlertSeverity) -> AlertSeverity {
        let rank: (AlertSeverity) -> Int = { severity in
            switch severity {
            case .info: return 0
            case .warning: return 1
            case .critical: return 2
            }
        }
        return rank(lhs) >= rank(rhs) ? lhs : rhs
    }

    func serviceState(for name: String) -> ServiceState {
        if let match = services.first(where: { $0.name == name }) {
            return match.state
        }
        return .other("inactive")
    }

    func resetLiveData() {
        overview = AppViewModel.makeEmptyOverview()
        network = []
        services = []
        alerts = []
        processes = []
        publicIP = nil
        lastUpdated = nil
        lastServicesUpdated = nil
        pollingService.lastPublicIPUpdated = nil
        lastMetricPersistedAt = nil
        lastMetricPersistenceSnapshot = nil
        cpuHistory = []
        dockerContainers = []
        dockerStats = [:]
        dockerError = nil
    }

    func stopNetworkStreaming() async {
        networkStreamTask?.cancel()
        networkStreamTask = nil
        networkStreamToken = UUID()
        isNetworkStreaming = false
        await networkMonitor.stopMonitoring()
    }

    func startNetworkStreaming() {
        guard connectionState == .connected else { return }
        networkStreamTask?.cancel()
        let token = UUID()
        networkStreamToken = token
        isNetworkStreaming = true
        networkStreamTask = Task { [weak self] in
            guard let self else { return }
            await networkMonitor.startMonitoring(host: hostConfig)
            defer {
                Task { @MainActor in
                    guard self.networkStreamToken == token else { return }
                    self.isNetworkStreaming = false
                    self.networkStreamTask = nil
                }
            }

            for await rates in await networkMonitor.updates() {
                guard !Task.isCancelled else { break }

                // Re-map the network array to apply updates
                self.network = self.network.map { sample in
                    guard let rate = rates[sample.name] else { return sample }
                    return NetworkInterfaceSample(
                        id: sample.id,
                        name: sample.name,
                        ipv4: sample.ipv4,
                        ipv6: sample.ipv6,
                        rxBytesPerSec: Double(rate.rx),
                        txBytesPerSec: Double(rate.tx),
                        rxTotalBytes: sample.rxTotalBytes,
                        txTotalBytes: sample.txTotalBytes,
                        isUp: sample.isUp,
                        isDefaultRoute: sample.isDefaultRoute,
                        speed: sample.speed,
                        rxHistory: sample.rxHistory,
                        txHistory: sample.txHistory
                    )
                }
            }
        }
    }

    static func makeEmptyOverview() -> OverviewMetrics {
        OverviewMetrics(
            timestamp: .distantPast,
            cpuUsagePercent: 0,
            cpuCores: [],
            cpuTemperature: nil,
            load1: 0,
            load5: 0,
            load15: 0,
            memUsedBytes: 0,
            memTotalBytes: 0,
            memFreeBytes: 0,
            memAvailableBytes: 0,
            memBuffersBytes: 0,
            memCachedBytes: 0,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            rootUsedBytes: 0,
            rootTotalBytes: 0,
            volumes: [],
            processCount: 0,
            uptimeSeconds: 0
        )
    }

    static func createDefaultServer() -> HostConfig {
        HostConfig(
            id: UUID(),
            displayName: "Demo Server",
            hostname: "192.168.1.100",
            port: 22,
            username: "root",
            authMethod: .none,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60
        )
    }

    func tmuxSessionName(for server: HostConfig) -> String {
        TmuxWorkspacePolicy.sanitizedSessionName(
            server.tmuxSessionName ?? "",
            fallbackID: server.id
        )
    }

    func setTmuxWorkspaceEnabled(_ enabled: Bool) async -> QuickActionResult {
        var server = hostConfig
        guard !isDemoMode else {
            server.tmuxEnabled = enabled
            server.tmuxSessionName = tmuxSessionName(for: server)
            updateServer(server)
            return .success(enabled ? "Demo tmux workspace enabled." : "Demo tmux workspace disabled.")
        }
        guard connectionState == .connected else {
            return .failure("Connect to the server before enabling tmux.")
        }
        if enabled {
            do {
                let caps = try await monitoringService.fetchCapabilities(host: server)
                capabilities = caps
                server.capabilities = caps
                guard caps.tmuxWorks else {
                    server.tmuxEnabled = false
                    updateServer(server)
                    return .failure("tmux is not available. Install tmux, then try again.")
                }
                let session = tmuxSessionName(for: server)
                _ = try await sshClient.execute(
                    on: server,
                    rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                    timeout: 10,
                    channel: .ops
                )
                server.tmuxEnabled = true
                server.tmuxSessionName = session
                updateServer(server)
                return .success("tmux workspace ready.")
            } catch {
                return .failure(error.localizedDescription)
            }
        } else {
            server.tmuxEnabled = false
            updateServer(server)
            return .success("tmux workspace disabled. Existing remote session was left untouched.")
        }
    }

    func captureTmuxWorkspace(lines: Int = 2000) async -> QuickActionResult {
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("$ echo demo\nDemo tmux workspace") }
        do {
            let session = tmuxSessionName(for: server)
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                timeout: 10,
                channel: .ops
            )
            let output = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.captureCommand(sessionName: session, lines: lines),
                timeout: 10,
                channel: .ops
            )
            return .success(output.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func sendToTmuxWorkspace(_ text: String, submit: Bool = true) async -> QuickActionResult {
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure("Command is empty.") }
        if isDemoMode { return .success("Sent to demo workspace.") }
        do {
            try requireAuthorizedRemoteAction(.tmuxSend)
        } catch {
            triggerHaptic(.warning)
            return .failure(error.localizedDescription)
        }
        do {
            let session = tmuxSessionName(for: server)
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                timeout: 10,
                channel: .ops
            )
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.sendLiteralCommand(sessionName: session, text: trimmed),
                timeout: 10,
                channel: .ops
            )
            if submit {
                _ = try await sshClient.execute(
                    on: server,
                    rawCommand: TmuxWorkspacePolicy.sendEnterCommand(sessionName: session),
                    timeout: 10,
                    channel: .ops
                )
            }
            return .success("Sent.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func interruptTmuxWorkspace() async -> QuickActionResult {
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Interrupted demo workspace.") }
        do {
            try requireAuthorizedRemoteAction(.tmuxSend)
        } catch {
            triggerHaptic(.warning)
            return .failure(error.localizedDescription)
        }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.interruptCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            return .success("Interrupt sent.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func killTmuxWorkspace() async -> QuickActionResult {
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Killed demo workspace.") }
        do {
            try requireAuthorizedRemoteAction(.tmuxSend)
        } catch {
            triggerHaptic(.warning)
            return .failure(error.localizedDescription)
        }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.killCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            return .success("tmux session killed.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func overviewFromSnapshot(
        _ snapshot: SystemSnapshot, processesCount: Int, cpuTemp: Double?
    ) -> OverviewMetrics {
        let rootVolume = snapshot.mounts.first(where: { $0.mountPoint == "/" })
        let volumes = snapshot.mounts.map {
            DiskVolume(
                mountPoint: $0.mountPoint,
                totalBytes: $0.totalBytes,
                usedBytes: $0.usedBytes,
                fsType: $0.fsType
            )
        }

        return OverviewMetrics(
            timestamp: Date(),
            cpuUsagePercent: snapshot.cpu.totalUsage,
            cpuCores: snapshot.cpu.perCore.map {
                CpuCoreLoad(id: $0.id, usagePercent: $0.totalUsage)
            },
            cpuTemperature: temperatures.cpu,
            load1: snapshot.cpu.load1,
            load5: snapshot.cpu.load5,
            load15: snapshot.cpu.load15,
            memUsedBytes: snapshot.memory.usedBytes,
            memTotalBytes: snapshot.memory.totalBytes,
            memFreeBytes: snapshot.memory.freeBytes,
            memAvailableBytes: snapshot.memory.availableBytes,
            memBuffersBytes: snapshot.memory.buffersBytes,
            memCachedBytes: snapshot.memory.cachedBytes,
            swapUsedBytes: snapshot.memory.swapUsedBytes,
            swapTotalBytes: snapshot.memory.swapTotalBytes,
            rootUsedBytes: rootVolume?.usedBytes ?? 0,
            rootTotalBytes: rootVolume?.totalBytes ?? 0,
            volumes: volumes,
            processCount: processesCount,
            uptimeSeconds: Int64(snapshot.cpu.uptimeSeconds)
        )
    }
}

extension AppViewModel.HapticEvent {
    var sensoryFeedback: SensoryFeedback {
        switch self {
        case .selection:
            return .selection
        case .light:
            return .impact(weight: .light)
        case .medium:
            return .impact(weight: .medium)
        case .heavy:
            return .impact(weight: .heavy)
        case .success:
            return .success
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}
