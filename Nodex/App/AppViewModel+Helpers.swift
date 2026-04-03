//
//  AppViewModel+Helpers.swift
//  Nodex
//

import Foundation
import SwiftData
import SwiftUI
import os

private let logger = Logger(subsystem: "dev.nodex", category: "helpers")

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

        guard autoConnect else { return }
        Task { await self.connect(assumeConnected: hasConnectedOnce, preservePrefetch: hasConnectedOnce) }
    }

    func sceneDidEnterBackground() {
        isSceneActive = false
        guard !isManuallyDisconnected, connectionState == .connected else { return }

        pollTask?.cancel()
        pollTask = nil
        inFlightPollOnceTask?.cancel()
        inFlightPollOnceTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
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

    nonisolated static func rateAwareNetwork(
        from interfaces: [NetworkInterfaceSample],
        previous: [NetworkInterfaceSample]
    ) -> [NetworkInterfaceSample] {
        let maxNetworkHistorySamples = 240
        let previousByName = Dictionary(
            uniqueKeysWithValues: previous.map { ($0.name, $0) }
        )
        var updatedInterfaces: [NetworkInterfaceSample] = []
        // Simple rate calc: assume 1s interval roughly, or just push to history.
        // Real implementation would use timestamps. For UI sparklines, raw history is fine.

        for interface in interfaces {
            let previousSample = previousByName[interface.name]
            var rxHist = previousSample?.rxHistory ?? []
            var txHist = previousSample?.txHistory ?? []

            rxHist.append(interface.rxBytesPerSec)
            txHist.append(interface.txBytesPerSec)
            if rxHist.count > maxNetworkHistorySamples {
                rxHist.removeFirst(rxHist.count - maxNetworkHistorySamples)
            }
            if txHist.count > maxNetworkHistorySamples {
                txHist.removeFirst(txHist.count - maxNetworkHistorySamples)
            }

            let sample = NetworkInterfaceSample(
                id: interface.id,
                name: interface.name,
                ipv4: interface.ipv4Address,
                ipv6: interface.ipv6Address,
                rxBytesPerSec: interface.rxBytesPerSec,
                txBytesPerSec: interface.txBytesPerSec,
                rxTotalBytes: interface.rxTotalBytes,
                txTotalBytes: interface.txTotalBytes,
                isUp: interface.isUp,
                isDefaultRoute: interface.isDefaultRoute,
                speed: interface.speed,
                rxHistory: rxHist,
                txHistory: txHist
            )
            updatedInterfaces.append(sample)
        }
        return updatedInterfaces
    }

    func addServer(_ server: HostConfig) {
        if isDemoMode && server.id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if !servers.contains(where: { $0.id == server.id }) {
            servers.append(server)
            saveServers()
            selectServer(server.id)
        }
    }

    func selectServer(_ id: UUID) {
        if isDemoMode && id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if selectedServerID != id {
            disconnect()
            selectedServerID = id
            saveServers()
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
            servers[idx] = server
            if server.id == selectedServerID, previous.publicIPEnabled != server.publicIPEnabled {
                publicIP = nil
                lastPublicIPUpdated = nil
                lastSlowPollDate = nil
            }
            saveServers()
        }
    }

    func deleteServer(_ id: UUID) {
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if let server = servers.first(where: { $0.id == id }) {
            // Cleanup Keychain
            switch server.authMethod {
            case .password(let kid), .keyData(let kid):
                KeychainHelper.delete(id: kid)
                KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: kid))
            default: break
            }
            if let sudoID = server.sudoKeychainID {
                KeychainHelper.delete(id: sudoID)
            }
            metricsStore.clearRecords(for: id)
            do {
                try KnownHostsStore.shared.remove(
                    host: server.hostname,
                    port: server.port,
                    username: server.username
                )
            } catch {
                logger.error("Host key removal failed: \(error.localizedDescription)")
            }
            // Disconnect if active
            if selectedServerID == id {
                disconnect(markManual: false)
                selectedServerID = nil
            }
        }
        servers.removeAll { $0.id == id }
        alertHistoryByServerID.removeValue(forKey: id)
        favoriteServerIDs.remove(id)
        saveFavoriteServers()
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        saveServers()
    }

    func saveServers() {
        guard let context = modelContext else {
            // Fallback to UserDefaults if context not available
            if let data = try? JSONEncoder().encode(servers) {
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            }
            return
        }

        // Delete existing records
        let descriptor = FetchDescriptor<ServerConfigRecord>()
        do {
            let existing = try context.fetch(descriptor)
            for record in existing {
                context.delete(record)
            }
        } catch {
            logger.error("Server save failed: \(error.localizedDescription)")
            return
        }

        // Insert current servers
        for server in servers {
            let record = ServerConfigRecord(from: server)
            context.insert(record)
        }

        do {
            try context.save()
        } catch {
            logger.error("Server save failed: \(error.localizedDescription)")
        }
    }

    func loadServers() {
        if let context = modelContext {
            let descriptor = FetchDescriptor<ServerConfigRecord>(
                sortBy: [SortDescriptor(\.createdAt)]
            )

            do {
                let records = try context.fetch(descriptor)
                servers = records.map { $0.toHostConfig() }
            } catch {
                logger.error("Server load failed: \(error.localizedDescription)")
            }
        } else {
            // Fallback to UserDefaults if context not available
            if let data = UserDefaults.standard.data(forKey: userDefaultsServersKey),
                let decoded = try? JSONDecoder().decode([HostConfig].self, from: data)
            {
                servers = decoded
            }
        }

        normalizeKeychainIDsIfNeeded()
        let validIDs = Set(servers.map(\.id))
        let prunedFavorites = favoriteServerIDs.intersection(validIDs)
        if prunedFavorites != favoriteServerIDs {
            favoriteServerIDs = prunedFavorites
            saveFavoriteServers()
        }
    }

    /// Called from the app entry point to inject the SwiftData context
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        loadServers()
        if isDemoMode && !servers.contains(where: { $0.id == Self.demoServerConfig.id }) {
            isDemoMode = false
        }
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
    }

    func normalizeKeychainIDsIfNeeded() {
        guard !servers.isEmpty else { return }
        var updatedServers: [HostConfig] = []
        var didChange = false

        for server in servers {
            var updated = server
            let targetAuthID = KeychainID.auth(for: server.id)
            switch server.authMethod {
            case .password(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .password(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyData(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .keyData(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyFile, .none:
                break
            }

            if let sudoID = server.sudoKeychainID {
                let targetSudoID = KeychainID.sudo(for: server.id)
                if migrateKeychainData(from: sudoID, to: targetSudoID) {
                    updated.sudoKeychainID = targetSudoID
                    didChange = true
                }
            }

            updatedServers.append(updated)
        }

        if didChange {
            servers = updatedServers
            saveServers()
        }
    }

    func migrateKeychainData(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return false }
        guard let data = KeychainHelper.read(id: oldID) else { return false }
        do {
            try KeychainHelper.save(id: newID, data: data)
            let oldPassphraseID = KeychainID.passphraseCompanion(for: oldID)
            let newPassphraseID = KeychainID.passphraseCompanion(for: newID)
            if let passphraseData = KeychainHelper.read(id: oldPassphraseID) {
                try? KeychainHelper.save(id: newPassphraseID, data: passphraseData)
                KeychainHelper.delete(id: oldPassphraseID)
            }
            KeychainHelper.delete(id: oldID)
            return true
        } catch {
            return false
        }
    }

    func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        favoriteServerIDs.contains(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        if favoriteServerIDs.contains(id) {
            favoriteServerIDs.remove(id)
        } else {
            favoriteServerIDs.insert(id)
        }
        saveFavoriteServers()
    }

    var serversSortedForSwitcher: [HostConfig] {
        servers.sorted { lhs, rhs in
            let leftFavorite = favoriteServerIDs.contains(lhs.id)
            let rightFavorite = favoriteServerIDs.contains(rhs.id)
            if leftFavorite != rightFavorite {
                return leftFavorite && !rightFavorite
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    func saveFavoriteServers() {
        if let data = try? JSONEncoder().encode(Array(favoriteServerIDs)) {
            UserDefaults.standard.set(data, forKey: userDefaultsFavoriteServersKey)
        }
    }

    func loadFavoriteServers() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsFavoriteServersKey),
            let decoded = try? JSONDecoder().decode([UUID].self, from: data)
        else {
            favoriteServerIDs = []
            return
        }
        favoriteServerIDs = Set(decoded)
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

    func shouldRunSlowPoll(now: Date) -> Bool {
        guard let last = lastSlowPollDate else { return true }
        return now.timeIntervalSince(last) >= 60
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

    func persistMetricSnapshot(fullSnapshot: SystemSnapshot, cpuUsage: Double) {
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

        metricsStore.addRecord(
            serverId: hostConfig.id,
            cpu: cpuUsage,
            memory: memPercent,
            disk: diskPercent,
            temperature: temperatures.cpu?.currentCelsius,
            networkRx: totalRx,
            networkTx: totalTx
        )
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
        lastPublicIPUpdated = nil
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
