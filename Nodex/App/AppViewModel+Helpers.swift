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

    /// The app is in front again, under the App Lock cover or not: the session it left open is kept.
    func cancelBackgroundDisconnect() {
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        BackgroundSessionKeeper.shared.end()
    }

    func sceneDidBecomeActive() {
        isSceneActive = true
        featurePollCoordinator.isPaused = false
        cancelBackgroundDisconnect()
        reconcileBackgroundAlertsWhenConnected()

        guard !isManuallyDisconnected, !servers.isEmpty else { return }

        if connectionState == .connected {
            if pollTask == nil {
                startPolling()
            } else {
                resumeRequestedFeaturePolls()
            }
            if heartbeatTask == nil {
                startHeartbeat()
            }
            return
        }

        // After a rejected or changed host key only the user's tap connects again (#8); connect() checks
        // the hold again when the queued task runs (D35).
        guard autoConnect, canConnectSelectedServer,
            !sshClient.isHeld(hostConfig.id)
        else { return }
        Task { await self.connect(assumeConnected: hasConnectedOnce, preservePrefetch: hasConnectedOnce) }
    }

    /// An iOS interruption (Control Center, a call banner, the app switcher): feature polls keep their
    /// cadence and skip the fetches that fall due, and none starts, until the scene is active again (#16).
    func sceneDidBecomeInactive() {
        featurePollCoordinator.isPaused = true
    }

    func sceneDidEnterBackground() {
        isSceneActive = false
        scheduleBackgroundHealthCheck()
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
        // Adding after a failed load reads the saved rows and favourites again.
        serversLoadFailed = serverStore.loadFailed
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        guard servers.contains(where: { $0.id == server.id }) else {
            triggerHaptic(.warning)
            return
        }
        selectServer(server.id)
        updateSystemSurfaceCatalog()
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
            updateSystemSurfaceCatalog()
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

    /// A background or toggle writer's save (tmux, capabilities, distro, journal, monitoring): only the
    /// fields it names, applied to the row as saved when this runs, loaded by `id`; never a copy of the
    /// server taken before an await (ServerPersistenceStore.update(_:_:)). False when the server is gone
    /// (a no-op) or its row could not be saved (nothing changes then).
    @discardableResult
    func updateServerFields(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == id }) else { return false }
        let previous = servers[idx]
        if isDemoMode && id == Self.demoServerConfig.id {
            // Demo changes (tmux, monitoring) last for the session only: the saved row stays
            // the exact fixture, so Exit can tell it from a real server and remove it.
            var server = previous
            for change in changes {
                change.apply(to: &server)
            }
            servers[idx] = server
        } else {
            let saved = serverStore.update(id, changes)
            servers = serverStore.servers
            guard saved else { return false }
        }
        didSaveServer(from: previous)
        return true
    }

    /// The server detail screen's leave-time save: the one caller that may change the row's connection
    /// settings and credential references (ServerPersistenceStore.commitCredentials). False as for
    /// updateServerFields.
    @discardableResult
    func commitServerCredentials(_ server: HostConfig) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == server.id }) else { return false }
        let previous = servers[idx]
        if isDemoMode && server.id == Self.demoServerConfig.id {
            servers[idx] = server
        } else {
            let saved = serverStore.commitCredentials(server)
            servers = serverStore.servers
            guard saved else { return false }
        }
        if let saved = servers.first(where: { $0.id == server.id }) {
            resetCapabilitiesIfTargetChanged(from: previous, to: saved)
            // A saved credential change ends a rejected credential's hold (D40).
            if saved.authMethod != previous.authMethod || saved.username != previous.username {
                sshClient.releaseCredentialHold(saved.id)
            }
        }
        didSaveServer(from: previous)
        return true
    }

    /// After a server's row changed: refresh the system surfaces; for the selected server, reset the
    /// public IP when its lookup was toggled and reconnect when a connection setting changed.
    private func didSaveServer(from previous: HostConfig) {
        updateSystemSurfaceCatalog()
        // A widget row belongs to the endpoint it was checked against (host, port, user).
        if let saved = servers.first(where: { $0.id == previous.id }),
            saved.hostname != previous.hostname || saved.port != previous.port || saved.username != previous.username
        {
            let id = previous.id
            Task { await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [id]) }
        }
        guard previous.id == selectedServerID, let server = servers.first(where: { $0.id == previous.id })
        else { return }

        if previous.publicIPEnabled != server.publicIPEnabled {
            clearPublicIP()
            pollingService.lastSlowPollDate = nil
        }

        // A Keychain slot move alone (the same password re-entered) is not a connection change.
        if ServerReconnectPolicy.requiresReconnect(from: previous, to: server) {
            // Prefetched data (counters for the first CPU and network rates) belongs to the endpoint it was
            // read from, so it is kept only when the host and port are unchanged (issue #26 item 26).
            let sameEndpoint = previous.hostname == server.hostname && previous.port == server.port
            disconnect(markManual: false, preservePrefetch: sameEndpoint)
            if canConnectSelectedServer {
                Task { await self.connect(preservePrefetch: sameEndpoint) }
            }
        }
    }

    /// False when the server was not deleted (the demo server, or the saved row could not be removed).
    @discardableResult
    func deleteServer(_ id: UUID) -> Bool {
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return false
        }

        // A refused save keeps the server whole: connection, selection, holds, alert settings and
        // shortcut entries stay as they are.
        let removed = servers.first(where: { $0.id == id })
        guard serverStore.delete(id, metricsStore: metricsStore) else { return false }

        // Disconnect if active
        if selectedServerID == id {
            disconnect(markManual: false)
            selectedServerID = nil
        }
        if let removed {
            releaseHostKeyHolds(ofDeleted: removed)
        }

        // Remove alert history for this server
        alertHistoryByServerID.removeValue(forKey: id)
        alertOverridesByServerID.removeValue(forKey: id)
        saveAlertOverrides()
        HealthRuleStore.remove(id)

        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        NodexShortcutServiceCatalogStore.removeServices(for: id)
        NodexShortcutContainerCatalogStore.removeContainers(for: id)
        Task { await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [id]) }

        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        updateSystemSurfaceCatalog()
        return true
    }

    func saveServers() {
        serverStore.save()
        updateSystemSurfaceCatalog()
    }

    func loadServers() {
        serverStore.load()
        serversLoadFailed = serverStore.loadFailed
        guard !serversLoadFailed else { return }
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        updateSystemSurfaceCatalog()
    }

    /// Retry on the screen that says the saved servers could not be read.
    func retryServerLoad() {
        guard let modelContext else { return }
        setModelContext(modelContext)
    }

    /// Called from the app entry point to inject the SwiftData context
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        serverStore.setModelContext(context)
        loadServers()
        guard !serversLoadFailed else { return }
        // Demo mode continues only while the saved demo row is exactly the fixture.
        if isDemoMode && serverStore.server(for: Self.demoServerConfig.id) != Self.demoServerConfig {
            isDemoMode = false
        }
        // Older builds left the demo server saved after Exit; drop it while it is untouched.
        if !isDemoMode,
            serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)
        {
            servers = serverStore.servers
            favoriteServerIDs = serverStore.favoriteServerIDs
            if selectedServerID == Self.demoServerConfig.id {
                selectedServerID = nil
            }
        }
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        updateSystemSurfaceCatalog()
    }

    func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        return serverStore.isFavorite(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        // The demo server is read-only in demo mode; its favourite is not saved either.
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        serverStore.toggleFavorite(id)
        favoriteServerIDs = serverStore.favoriteServerIDs
        updateSystemSurfaceCatalog()
    }

    var serversSortedForSwitcher: [HostConfig] {
        return serverStore.serversSortedForSwitcher
    }

    var serverSectionsForSwitcher: [ServerGroupSection] {
        serverStore.serverSectionsForSwitcher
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

    func loadAlertOverrides() {
        guard
            let data = UserDefaults.standard.data(forKey: userDefaultsAlertOverridesKey),
            let decoded = try? JSONDecoder().decode([UUID: [String: AlertLocalState]].self, from: data)
        else {
            alertOverridesByServerID = [:]
            return
        }
        alertOverridesByServerID = decoded
    }

    func saveAlertOverrides() {
        guard let data = try? JSONEncoder().encode(alertOverridesByServerID) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsAlertOverridesKey)
    }

    func loadSavedLogSearches() {
        guard
            let data = UserDefaults.standard.data(forKey: userDefaultsSavedLogSearchesKey),
            let decoded = try? JSONDecoder().decode([UUID: [SavedLogSearch]].self, from: data)
        else {
            savedLogSearchesByServerID = [:]
            return
        }
        savedLogSearchesByServerID = decoded
    }

    func saveSavedLogSearches() {
        guard let data = try? JSONEncoder().encode(savedLogSearchesByServerID) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsSavedLogSearchesKey)
    }

    func savedLogSearches(
        serverID: UUID? = nil,
        kind: SavedLogSearchKind? = nil
    ) -> [SavedLogSearch] {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return [] }
        let searches = savedLogSearchesByServerID[effectiveServerID] ?? []
        guard let kind else { return searches }
        return searches.filter { $0.kind == kind }
    }

    func saveLogSearch(_ savedSearch: SavedLogSearch, serverID: UUID? = nil, maxCount: Int = 12) {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return }
        let existing = savedLogSearchesByServerID[effectiveServerID] ?? []
        savedLogSearchesByServerID[effectiveServerID] = SavedLogSearchPolicy.upsert(
            savedSearch,
            into: existing,
            maxCount: maxCount
        )
        saveSavedLogSearches()
    }

    func deleteLogSearch(_ id: UUID, serverID: UUID? = nil) {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return }
        guard var searches = savedLogSearchesByServerID[effectiveServerID] else { return }
        searches.removeAll { $0.id == id }
        if searches.isEmpty {
            savedLogSearchesByServerID[effectiveServerID] = nil
        } else {
            savedLogSearchesByServerID[effectiveServerID] = searches
        }
        saveSavedLogSearches()
    }

    func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard !isDemoMode else { return }

        let target = hostConfig
        heartbeatTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected && selectedServerID == target.id {
                // TCP keepalive handles OS-level probing; this just measures round-trip latency.
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                guard !Task.isCancelled, selectedServerID == target.id else { return }
                if connectionState == .connected {
                    let start = Date()
                    do {
                        _ = try await sshClient.execute(
                            on: target, plan: .shell("echo ok", timeout: 10, readOnly: true))
                        guard !Task.isCancelled, selectedServerID == target.id else { return }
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

    /// Stores one history row for a core poll. Only what this poll measured is written: `cpuUsage` is nil
    /// until a counter delta exists, the root disk is recorded only when the poll carried mounts, and the
    /// temperature only when `freshTemperature` was read now. Everything else stays a gap, never a zero.
    func persistMetricSnapshot(
        fullSnapshot: SystemSnapshot,
        cpuUsage: Double?,
        freshTemperature: Double? = nil,
        now: Date = Date(),
        serverID: UUID
    ) {
        guard !isDemoMode, selectedServerID == serverID else { return }

        let rootVolume = fullSnapshot.mounts.first(where: { $0.mountPoint == "/" })
        let readings = MetricReadingPolicy.polledReadings(
            now: now,
            cpu: cpuUsage,
            memoryUsed: fullSnapshot.memory.usedBytes,
            memoryTotal: fullSnapshot.memory.totalBytes,
            freshRoot: rootVolume.map { (used: $0.usedBytes, total: $0.totalBytes) },
            freshTemperature: freshTemperature
        )
        let hasNetwork = !fullSnapshot.interfaces.isEmpty
        let totalRx = fullSnapshot.interfaces.reduce(Int64(0)) { SaturatingArithmetic.add($0, $1.rxTotalBytes) }
        let totalTx = fullSnapshot.interfaces.reduce(Int64(0)) { SaturatingArithmetic.add($0, $1.txTotalBytes) }

        // The change test compares like with like: a field this poll did not measure keeps its earlier
        // value instead of counting as a drop to zero.
        let previous = lastMetricPersistenceSnapshot
        let currentSnapshot = MetricPersistenceSnapshot(
            cpuUsage: readings.cpu ?? previous?.cpuUsage ?? 0,
            memoryUsage: readings.memory ?? previous?.memoryUsage ?? 0,
            diskUsage: readings.disk ?? previous?.diskUsage ?? 0,
            networkRxBytes: totalRx,
            networkTxBytes: totalTx
        )
        guard MetricPersistencePolicy.shouldPersist(
            now: now,
            lastPersistedAt: lastMetricPersistedAt,
            current: currentSnapshot,
            previous: previous
        ) else { return }

        metricsStore.addRecord(
            serverId: serverID,
            cpu: readings.cpu,
            memory: readings.memory,
            disk: readings.disk,
            temperature: readings.temperature,
            networkRx: hasNetwork ? totalRx : nil,
            networkTx: hasNetwork ? totalTx : nil,
            diskObservedAt: readings.diskObservedAt,
            temperatureObservedAt: readings.temperatureObservedAt,
            timestamp: now
        )
        lastMetricPersistedAt = now
        lastMetricPersistenceSnapshot = currentSnapshot
    }

    /// Records slow readings (root capacity, thermal) at the moment the static poll observed them. The row
    /// carries nothing else, so CPU, memory and network stay gaps at that instant.
    func persistSlowReadings(
        rootUsed: Int64?, rootTotal: Int64?, temperature: Double?, now: Date = Date(), serverID: UUID
    ) {
        guard !isDemoMode, selectedServerID == serverID else { return }
        let disk = rootUsed.flatMap { used in rootTotal.flatMap { MetricReadingPolicy.percent(used: used, total: $0) } }
        guard disk != nil || temperature != nil else { return }
        metricsStore.addRecord(
            serverId: serverID, cpu: nil, memory: nil, disk: disk,
            temperature: temperature, networkRx: nil, networkTx: nil,
            diskObservedAt: disk == nil ? nil : now,
            temperatureObservedAt: temperature == nil ? nil : now,
            timestamp: now
        )
    }

    /// Everything the server shortcut catalogue stores. A write happens only when this changes.
    struct SurfaceCatalogPayload: Equatable {
        var servers: [NodexShortcutServerCatalogEntry]
        var selectedServerID: UUID?
    }

    func updateSystemSurfaceCatalog() {
        let catalog = servers.map { server in
            NodexShortcutServerCatalogEntry(
                id: server.id,
                displayName: server.displayName,
                groupName: server.groupName,
                hostname: server.hostname,
                tags: server.tags,
                hasDocker: server.capabilities?.hasDocker == true,
                isFavorite: favoriteServerIDs.contains(server.id)
            )
        }
        let payload = SurfaceCatalogPayload(servers: catalog, selectedServerID: selectedServerID)
        guard surfaceCatalogGate.shouldPublish(payload) else { return }

        if let data = try? JSONEncoder().encode(ShortcutCatalogPolicy.defaultActions()) {
            NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.shortcutsCatalogKey)
        }
        NodexShortcutServerCatalogStore.save(servers: catalog, selectedServerID: selectedServerID)
    }

    func updateServiceShortcutCatalog(for serverID: UUID, services: [ServiceInfo]) {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        let catalog = services.map { service in
            NodexShortcutServiceCatalogEntry(
                id: NodexShortcutServiceCatalogEntry.makeID(serverID: serverID, unitName: service.name),
                serverID: serverID,
                serverDisplayName: server.displayName,
                serverGroupName: server.groupName,
                unitName: service.name,
                unitDescription: service.description,
                activeState: service.activeState,
                isFailed: service.state == .failed || service.activeState == "failed" || service.subState == "failed"
            )
        }
        NodexShortcutServiceCatalogStore.saveServices(catalog, for: serverID)
    }

    func updateContainerShortcutCatalog(for serverID: UUID, containers: [DockerContainer]) {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        let catalog = containers.map { container in
            NodexShortcutContainerCatalogEntry(
                id: NodexShortcutContainerCatalogEntry.makeID(serverID: serverID, containerID: container.id),
                serverID: serverID,
                serverDisplayName: server.displayName,
                serverGroupName: server.groupName,
                containerID: container.id,
                containerName: container.name,
                image: container.image,
                status: container.status.displayName,
                composeProject: container.composeProject,
                podName: container.podName,
                isRunning: container.isRunning
            )
        }
        NodexShortcutContainerCatalogStore.saveContainers(catalog, for: serverID)
    }

    func currentHealthFacts() -> HealthFacts {
        let memoryUsage: Double? =
            overview.memTotalBytes > 0
            ? (Double(overview.memUsedBytes) / Double(overview.memTotalBytes)) * 100
            : nil
        let diskUsage: Double? =
            overview.rootTotalBytes > 0
            ? (Double(overview.rootUsedBytes) / Double(overview.rootTotalBytes)) * 100
            : nil
        let failedServices = Set(
            services
                .filter { $0.state == .failed || $0.activeState == "failed" || $0.subState == "failed" }
                .map(\.name)
        )

        return HealthFacts(
            cpuUsage: (overview.cpuUsagePercent.isFinite && !overview.cpuIsWaiting) ? overview.cpuUsagePercent : nil,
            memoryUsage: memoryUsage,
            diskUsage: diskUsage,
            failedServices: failedServices
        )
    }

    func evaluateHealthRules(_ rules: [HealthRule]) async -> [HealthFinding] {
        let host = hostConfig
        var facts = currentHealthFacts()
        if connectionState == .connected {
            if let probeFacts = try? await monitoringService.fetchHealthProbeFacts(host: host, rules: rules) {
                guard !Task.isCancelled, selectedServerID == host.id else { return [] }
                facts.openPorts.formUnion(probeFacts.openPorts)
                facts.httpResults.merge(probeFacts.httpResults) { _, new in new }
                facts.gpuUsage = probeFacts.gpuUsage ?? facts.gpuUsage
            }
        }
        return HealthRuleEngine.evaluate(rules: rules, facts: facts)
    }

    /// Foreground Evaluate Now (#34). Reads the facts on the host with the same coverage rules as the
    /// background check, so a rule whose reading could not be gathered is reported as unevaluated rather
    /// than judged from empty defaults. Returns nil when the server changed or the task was cancelled
    /// while the probe ran, so a superseded run cannot replace another server's results.
    func evaluateHealthRulesOutcome(_ rules: [HealthRule]) async -> ForegroundHealthOutcome? {
        let host = hostConfig
        let enabled = rules.filter(\.enabled)
        guard connectionState == .connected else {
            return ForegroundHealthEvaluator.evaluate(
                rules: enabled, facts: nil, coverage: .none, unavailable: .notConnected, checkedAt: .now)
        }
        var facts: HealthFacts?
        var coverage = BackgroundFactCoverage.none
        var unavailable: HealthRuleUnavailableReason?
        do {
            if try BackgroundHostFactsPolicy.command(for: enabled) != nil {
                let result = try await monitoringService.fetchBackgroundHostFacts(host: host, rules: enabled)
                facts = result.facts
                coverage = result.coverage
            } else {
                facts = HealthFacts()
            }
        } catch {
            unavailable = .probeFailed
        }
        guard !Task.isCancelled, selectedServerID == host.id else { return nil }
        let firing = AlertReNotificationPolicy.firingSeverities(
            BackgroundAlertStore.loadState().firing[host.id] ?? [:])
        return ForegroundHealthEvaluator.evaluate(
            rules: enabled, facts: facts, coverage: coverage, unavailable: unavailable, checkedAt: .now,
            firing: firing)
    }

    func importSSHConfigHosts(_ candidates: [SSHConfigHostCandidate]) -> SSHConfigImportSummary {
        let plan = SSHConfigImportPolicy.plan(
            candidates: candidates,
            fallbackUsername: hostConfig.username,
            saved: servers.map { (hostname: $0.hostname, port: $0.port, username: $0.username) },
            isDemoMode: isDemoMode
        )
        for addition in plan.additions {
            let candidate = addition.candidate
            addServer(
                HostConfig(
                    id: UUID(),
                    displayName: candidate.alias,
                    hostname: candidate.hostname,
                    port: candidate.port,
                    username: addition.username,
                    authMethod: candidate.identityFile.map(AuthMethod.keyFile) ?? .none,
                    sudoKeychainID: nil,
                    pollIntervalSeconds: max(2, hostConfig.pollIntervalSeconds),
                    alertLookbackMinutes: hostConfig.alertLookbackMinutes,
                    publicIPEnabled: true,
                    distro: hostConfig.distro
                )
            )
        }
        return plan.summary
    }

    func createSupportBundle(includeDocker: Bool) async throws -> URL {
        let host = hostConfig
        let demo = isDemoMode
        guard demo || connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Connect before creating a support bundle."]
            )
        }

        let remoteArchiveData: Data?
        if demo {
            remoteArchiveData = nil
        } else {
            let base64 = try await monitoringService.fetchSupportBundleBase64(
                host: host,
                includeDocker: includeDocker
            )
            guard let decoded = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
                throw NSError(
                    domain: "Nodex",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Remote bundle output could not be decoded."]
                )
            }
            remoteArchiveData = decoded
        }

        guard let diagnostics = await localDiagnosticsReport(forServer: host.id) else {
            throw NSError(
                domain: "Nodex",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The selected server changed while the bundle was prepared. Create it again."]
            )
        }
        let attachments = SupportBundleAttachmentPolicy.attachments(
            diagnosticsReport: diagnostics,
            actionTranscripts: Array(ActionTranscriptScope.entries(actionTranscripts, serverID: host.id, limit: maxActionTranscriptEntries).reversed())
        )
        let fileName = "nodex-support-\(safeFilenameComponent(host.displayName))-\(host.id.uuidString.prefix(8)).nodexbundle"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName, isDirectory: true)
        try assembleSupportBundle(
            destinationURL: url,
            remoteArchiveData: remoteArchiveData,
            attachments: attachments
        )
        return url
    }

    func localDiagnosticsReport() async -> String {
        await localDiagnosticsReport(forServer: hostConfig.id) ?? ""
    }

    /// Returns `nil` when the selected server is no longer `serverID` once the metrics arrive, so a report can
    /// never mix one server's label with another server's contents.
    func localDiagnosticsReport(forServer serverID: UUID) async -> String? {
        let metrics = await sshClient.commandMetricsSnapshot()
        guard hostConfig.id == serverID else { return nil }
        let sshDiagnostics = SSHDiagnosticLog.shared.dump(for: hostConfig)
        let averageDuration =
            metrics.isEmpty ? 0 : metrics.map(\.duration).reduce(0, +) / Double(metrics.count)
        let fallbackCount = metrics.filter(\.fallbackUsed).count
        let timeoutCount = metrics.filter(\.timedOut).count
        let recentMetrics = metrics.suffix(20).map {
            "\($0.timestamp.formatted(date: .abbreviated, time: .standard)) \($0.label) \(String(format: "%.2fs", $0.duration)) \($0.outputBytes)b fallback=\($0.fallbackUsed)"
        }.joined(separator: "\n")
        let recentActions = ActionTranscriptScope.entries(actionTranscripts, serverID: serverID, limit: 20).reversed().map(ActionTranscriptFormatter.renderLine).joined(separator: "\n")

        let report = """
        Nodex Diagnostics
        Generated: \(Date().formatted(date: .abbreviated, time: .standard))
        Server: \(hostConfig.displayName) (\(hostConfig.hostname):\(hostConfig.port))
        Auth: \(hostConfig.authMethod.diagnosticDescription)
        Connection: \(connectionState)
        Last updated: \(lastUpdated?.formatted(date: .abbreviated, time: .standard) ?? "Never")
        Capabilities: \(String(describing: capabilities ?? hostConfig.capabilities))
        Alerts: \(alerts.count)
        Services: \(services.count)
        Docker: containers=\(dockerContainers.count) stats=\(dockerStats.count)
        Command metrics: count=\(metrics.count) avg=\(String(format: "%.2fs", averageDuration)) fallbacks=\(fallbackCount) timeouts=\(timeoutCount)

        Recent command metrics:
        \(recentMetrics.isEmpty ? "None" : recentMetrics)

        Recent action transcripts:
        \(recentActions.isEmpty ? "None" : recentActions)

        SSH diagnostics:
        \(sshDiagnostics.isEmpty ? "None" : sshDiagnostics)
        """
        return RedactionPolicy.redact(report)
    }

    func commandMetrics() async -> [CommandMetricSample] {
        await sshClient.commandMetricsSnapshot()
    }

    func fetchLogExplorer(_ request: LogExplorerRequest) async -> String {
        if isDemoMode {
            return "May 06 19:30:00 demo nginx[42]: upstream timeout\nMay 06 19:31:00 demo systemd[1]: nginx.service healthy"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            return try await monitoringService.fetchLogExplorer(
                host: hostConfig,
                request: request,
                useRoot: journalUseRoot
            )
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchProcessInspector(sort: NodexCore.ProcessSort, limit: Int) async -> String {
        if isDemoMode {
            return """
            PID PPID USER %CPU %MEM STAT ELAPSED COMMAND
            234 1 root 12.5 4.2 S 02:10 python3 backend.py
            456 1 www-data 5.2 8.1 S 01:44 nginx worker
            """
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            return try await monitoringService.fetchProcessInspector(host: hostConfig, sort: sort, limit: limit)
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchStorageHealth() async -> String {
        if isDemoMode {
            return "No storage findings."
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let report = try await monitoringService.fetchStorageHealth(host: hostConfig)
            return formatFindings(report.findings, empty: "No storage findings.")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchSecurityUpdateReport() async -> String {
        if isDemoMode {
            return "Updates: 2\nOpen ports: 22, 80, 443\nFailed SSH logins: 0\nReboot required: no"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let report = try await monitoringService.fetchSecurityUpdateReport(host: hostConfig)
            // A reading the server could not give says "not checked", never 0 or "no".
            var lines = report.summaryLines
            let findings = formatFindings(report.findings, empty: "No security findings.")
            lines.append("")
            lines.append(findings)
            return lines.joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchAutoDiscoveryReport() async -> String {
        if isDemoMode {
            return "web nginx\ndatabase postgresql\ncontainer proxy/nginx"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let items = try await monitoringService.fetchAutoDiscoveryReport(host: hostConfig)
            guard !items.isEmpty else { return "No workloads discovered." }
            return items.map { "\($0.kind.rawValue) \($0.name)\($0.detail.isEmpty ? "" : " - \($0.detail)")" }
                .joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func runUptimeChecks(_ checks: [UptimeCheck]) async -> String {
        if isDemoMode {
            return "http web up 200\ntcp ssh up ok\ndns dns up ok\nping edge down fail"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let results = try await monitoringService.runUptimeChecks(host: hostConfig, checks: checks)
            guard !results.isEmpty else { return "No uptime checks configured." }
            return results.map { "\($0.kind) \($0.name) \($0.isUp ? "up" : "down") \($0.detail)" }
                .joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchIntegrationMetrics() async -> String {
        if isDemoMode {
            return "node_load1 = 0.42\ncpu.total = 12.5\nmem.percent = 44.0"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let values = try await monitoringService.fetchIntegrationMetrics(host: hostConfig)
            guard !values.isEmpty else { return "No Prometheus, Glances, or Netdata metrics found on localhost." }
            return values.keys.sorted().prefix(40).map { key in
                "\(key) = \(String(format: "%.3f", values[key] ?? 0))"
            }.joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchDockerLogExplorer(
        containerID: String,
        lines: Int,
        sinceMinutes: Int,
        search: String?,
        windowEnd: Date? = nil
    ) async -> String {
        if isDemoMode {
            return "2026-05-06T19:30:00Z demo container log line\n2026-05-06T19:31:00Z request ok"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            return try await monitoringService.fetchDockerLogExplorer(
                host: hostConfig,
                containerID: containerID,
                lines: lines,
                sinceMinutes: sinceMinutes,
                search: search,
                windowEnd: windowEnd
            )
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func anomalyReport() -> String {
        let records = metricsStore.records(for: hostConfig.id, lastHours: 24)
        let cpuSamples = records.isEmpty ? cpuHistory.map(\.value) : records.compactMap(\.cpuUsage)
        let memorySamples = records.compactMap(\.memoryUsage)
        let diskSamples = records.compactMap(\.diskUsage)
        var findings: [LinuxMonitorFinding] = []
        if let finding = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: cpuSamples, current: overview.cpuUsagePercent) {
            findings.append(finding)
        }
        if let memory = currentMemoryUsagePercent(),
           let finding = AnomalyBaselinePolicy.evaluate(metric: "memory", samples: memorySamples, current: memory) {
            findings.append(finding)
        }
        if let disk = currentDiskUsagePercent(),
           let finding = AnomalyBaselinePolicy.evaluate(metric: "disk", samples: diskSamples, current: disk) {
            findings.append(finding)
        }
        return formatFindings(findings, empty: "No anomalies with current local history.")
    }

    func shortcutCatalogReport() -> String {
        updateSystemSurfaceCatalog()
        let shortcuts = ShortcutCatalogPolicy.defaultActions()
            .map { "\($0.identifier) - \($0.title)" }
            .joined(separator: "\n")
        return """
        Shortcuts:
        \(shortcuts)
        """
    }

    private func safeFilenameComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = value
            .replacingOccurrences(of: " ", with: "-")
            .components(separatedBy: allowed.inverted)
            .joined()
        return cleaned.isEmpty ? "server" : cleaned
    }

    private func currentMemoryUsagePercent() -> Double? {
        guard overview.memTotalBytes > 0 else { return nil }
        return (Double(overview.memUsedBytes) / Double(overview.memTotalBytes)) * 100
    }

    private func currentDiskUsagePercent() -> Double? {
        guard overview.rootTotalBytes > 0 else { return nil }
        return (Double(overview.rootUsedBytes) / Double(overview.rootTotalBytes)) * 100
    }

    private func formatFindings(_ findings: [LinuxMonitorFinding], empty: String) -> String {
        guard !findings.isEmpty else { return empty }
        return findings
            .map { "[\($0.severity.rawValue)] \($0.title): \($0.message)" }
            .joined(separator: "\n")
    }

    func appendSSHLog(_ entry: SSHLogEntry) {
        sshLogs.append(entry)
        if sshLogs.count > maxSSHLogEntries { sshLogs.removeFirst() }
    }

    func appendActionTranscript(_ entry: ActionTranscriptEntry) {
        actionTranscripts.append(entry)
        if actionTranscripts.count > maxActionTranscriptEntries {
            actionTranscripts.removeFirst(actionTranscripts.count - maxActionTranscriptEntries)
        }
    }

    /// History for one server only. Entries recorded without a server identity are never returned.
    func recentActionTranscripts(
        for target: String? = nil,
        serverID: UUID,
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        ActionTranscriptScope.entries(actionTranscripts, serverID: serverID, target: target, window: window, limit: limit)
    }

    func acknowledgeAlert(_ alert: AlertItem, now: Date = .now) {
        mutateAlertOverride(for: alert, now: now) { current in
            let next = AlertLocalOverridePolicy.acknowledge(
                current: current.map { .init(acknowledgedAt: $0.acknowledgedAt, snoozedUntil: $0.snoozedUntil) },
                now: now
            )
            return AlertLocalState(acknowledgedAt: next.acknowledgedAt, snoozedUntil: next.snoozedUntil)
        }
    }

    func snoozeAlert(_ alert: AlertItem, duration: TimeInterval, now: Date = .now) {
        mutateAlertOverride(for: alert, now: now) { current in
            let next = AlertLocalOverridePolicy.snooze(
                current: current.map { .init(acknowledgedAt: $0.acknowledgedAt, snoozedUntil: $0.snoozedUntil) },
                duration: duration,
                now: now
            )
            return AlertLocalState(acknowledgedAt: next.acknowledgedAt, snoozedUntil: next.snoozedUntil)
        }
    }

    func clearAlertOverride(_ alert: AlertItem) {
        guard let serverID = selectedServerID else { return }
        let key = Self.alertKey(for: alert)
        alertOverridesByServerID[serverID]?[key] = nil
        if alertOverridesByServerID[serverID]?.isEmpty == true {
            alertOverridesByServerID[serverID] = nil
        }
        saveAlertOverrides()
        applyAlertOverridesForSelectedServer(now: .now)
    }

    func applyAlertOverridesForSelectedServer(now: Date = .now) {
        guard let serverID = selectedServerID else { return }
        let overrides = alertOverridesByServerID[serverID] ?? [:]

        if var history = alertHistoryByServerID[serverID] {
            for key in history.keys {
                history[key]?.localState = overrides[key]
            }
            alertHistoryByServerID[serverID] = history
        }

        alerts = alerts.compactMap { alert in
            var copy = alert
            copy.localState = overrides[Self.alertKey(for: alert)]
            return copy.localState?.isSnoozed(now: now) == true ? nil : copy
        }
    }

    private func mutateAlertOverride(
        for alert: AlertItem,
        now: Date,
        update: (AlertLocalState?) -> AlertLocalState
    ) {
        guard let serverID = selectedServerID else { return }
        let key = Self.alertKey(for: alert)
        var overrides = alertOverridesByServerID[serverID] ?? [:]
        overrides[key] = update(overrides[key])
        alertOverridesByServerID[serverID] = overrides
        saveAlertOverrides()
        applyAlertOverridesForSelectedServer(now: now)
    }

    private func assembleSupportBundle(
        destinationURL: URL,
        remoteArchiveData: Data?,
        attachments: [SupportBundleAttachment]
    ) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        if let remoteArchiveData {
            let remoteURL = destinationURL.appendingPathComponent("remote-support.tgz")
            try remoteArchiveData.write(to: remoteURL, options: .atomic)
        } else {
            let demoURL = destinationURL.appendingPathComponent("nodex-demo.txt")
            try Data("Nodex demo support bundle\n".utf8).write(to: demoURL, options: .atomic)
        }

        for attachment in attachments {
            let url = destinationURL.appendingPathComponent(attachment.relativePath)
            try Data(attachment.contents.utf8).write(to: url, options: .atomic)
        }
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
        hasServiceListing = false
        alerts = []
        alertsCheck = AlertsCheckStatus()
        lastNetworkFrameAt = nil
        // A failed capability check belongs to that connection; a new one checks again.
        capabilityDetectionError = nil
        lastUpdated = nil
        // Latency belongs to the server it was measured on.
        lastPingLatency = nil
        lastServicesUpdated = nil
        lastServicesListed = nil
        // A failed listing belongs to its server: the next one may never fetch (no credentials, or held).
        servicesError = nil
        // The next connection may be to another server, whose distribution was not read yet.
        distroDetectionAttempted = false
        clearPublicIP()
        lastMetricPersistedAt = nil
        lastMetricPersistenceSnapshot = nil
        cpuHistory = []
        dockerContainers = []
        dockerStats = [:]
        dockerError = nil
        dockerContainersLoaded = false
        dockerStatsUpdatedAt = nil
    }

    /// Records one lookup. A failed lookup keeps the cached address and its age; it only dates the attempt.
    func recordPublicIPResult(_ ip: String?, at date: Date) {
        publicIPRecord.record(result: ip, at: date)
        publicIP = publicIPRecord.address
        pollingService.lastPublicIPUpdated = date
    }

    func clearPublicIP() {
        publicIPRecord = PublicIPRecord()
        publicIP = nil
        pollingService.lastPublicIPUpdated = nil
    }

    func stopNetworkStreaming() async {
        networkStreamTask?.cancel()
        networkStreamTask = nil
        networkStreamToken = UUID()
        isNetworkStreaming = false
        lastNetworkFrameAt = nil
        await networkMonitor.stopMonitoring()
    }

    func startNetworkStreaming() {
        guard connectionState == .connected else { return }
        networkStreamTask?.cancel()
        let token = UUID()
        networkStreamToken = token
        isNetworkStreaming = true
        lastNetworkFrameAt = nil
        // The server selected now: a start that runs after a switch still streams, and reports, this one (D46).
        let host = hostConfig
        let serverID = host.id
        networkStreamTask = Task { [weak self] in
            guard let self else { return }
            // Subscribed before the stream starts, so a stream that ends at once (a held server) ends this loop.
            let updates = await networkMonitor.updates()
            // A Stop (or a newer Start) while this awaited its subscription: start no hidden monitor (D48).
            guard !Task.isCancelled, networkStreamToken == token else { return }
            // Through the gate; a rejected credential or key ends the stream and holds the server (D42).
            await networkMonitor.startMonitoring(host: host, client: sshClient) { [weak self] error in
                await self?.stopForHostKeyFailure(error, serverID: serverID)
            }
            defer {
                Task { @MainActor in
                    guard self.networkStreamToken == token else { return }
                    self.isNetworkStreaming = false
                    self.lastNetworkFrameAt = nil
                    self.networkStreamTask = nil
                }
            }

            for await rates in updates {
                guard self.mayApplyResult(for: serverID), self.networkStreamToken == token else { break }
                // Every update is one valid frame; the first only sets the baseline and carries no rates.
                self.lastNetworkFrameAt = Date()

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
                        txHistory: sample.txHistory,
                        linkState: sample.linkState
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
            uptimeSeconds: 0,
            cpuIsWaiting: true,
            rootObservedAt: nil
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
        // Taken for the remote checks only: every save names its own fields, by ID, onto the row as
        // saved when it lands (the user may change the host or password during the awaits).
        let server = hostConfig
        guard !isDemoMode else {
            updateServerFields(server.id, [.tmuxEnabled(enabled), .tmuxSessionName(tmuxSessionName(for: server))])
            return .success(enabled ? "Demo tmux workspace enabled." : "Demo tmux workspace disabled.")
        }
        guard connectionState == .connected else {
            return .failure("Connect to the server before enabling tmux.")
        }
        if enabled {
            do {
                let caps = try await monitoringService.fetchCapabilities(host: server)
                capabilities = caps
                guard caps.tmuxWorks else {
                    updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(false)])
                    return .failure("tmux is not available. Install tmux, then try again.")
                }
                let session = tmuxSessionName(for: server)
                _ = try await sshClient.execute(
                    on: server,
                    rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                    timeout: 10,
                    channel: .ops
                )
                updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(true), .tmuxSessionName(session)])
                return .success("tmux workspace ready.")
            } catch {
                return .failure(error.localizedDescription)
            }
        } else {
            updateServerFields(server.id, [.tmuxEnabled(false)])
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
                plan: .shell(
                    TmuxWorkspacePolicy.captureCommand(sessionName: session, lines: lines),
                    timeout: 10,
                    readOnly: true
                ),
                sudoPassword: nil
            )
            return .success(output.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Sends run strictly one at a time (D61): each waits for the previous send to finish before it writes, so one
    /// send's literal text and its Enter are never split by another send's text. The active server is captured on
    /// entry (D62): a send that waited in the queue writes nothing if another server is active when its turn comes.
    /// `expectedServerID` is the server on screen when the user tapped; the call itself can start after a switch.
    func sendToTmuxWorkspace(
        _ text: String, submit: Bool = true, expectedServerID: UUID? = nil
    ) async -> QuickActionResult {
        let queuedFor = expectedServerID ?? hostConfig.id
        let previous = tmuxSendTail
        let send = Task { @MainActor in
            await previous?.value
            return await self.sendToTmuxWorkspaceNow(text, submit: submit, queuedFor: queuedFor)
        }
        tmuxSendTail = Task { _ = await send.value }
        return await send.value
    }

    private func sendToTmuxWorkspaceNow(_ text: String, submit: Bool, queuedFor: UUID) async -> QuickActionResult {
        let server = hostConfig
        guard server.id == queuedFor else { return .failure("Not sent: the active server changed while this send waited.") }
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure("Command is empty.") }
        if isDemoMode { return .success("Sent to demo workspace.") }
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

    func interruptTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Interrupted demo workspace.") }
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

    func killTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Killed demo workspace.") }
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
        _ snapshot: SystemSnapshot, cpuTemp: Double?, cpuIsWaiting: Bool = false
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
            uptimeSeconds: SaturatingArithmetic.int64(snapshot.cpu.uptimeSeconds),
            cpuIsWaiting: cpuIsWaiting,
            rootObservedAt: rootVolume == nil ? nil : Date()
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
