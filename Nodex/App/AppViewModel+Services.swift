//
//  AppViewModel+Services.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI

extension AppViewModel {

    // MARK: - Feature Polling

    // (Network, Services, Docker, etc.)

    func startServicesPolling() {
        monitorSession.requestFeature(.services)
        let serverID = hostConfig.id
        featurePollCoordinator.start(
            feature: .services,
            configuredPollInterval: { self.configuredPollInterval },
            serverPollInterval: { self.hostConfig.pollIntervalSeconds },
            canContinue: { self.featurePollMayContinue(.services, on: serverID) },
            poll: { await self.refreshServicesForPolling() }
        )
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    /// Whether a feature poll started on `serverID` may fetch again: its screen still asks for it, the
    /// scene is in the foreground and the user has neither disconnected nor switched servers.
    func featurePollMayContinue(_ feature: ServerMonitorFeature, on serverID: UUID) -> Bool {
        monitorSession.requestedFeatures.contains(feature) && !isManuallyDisconnected && isSceneActive
            && selectedServerID == serverID
    }

    func stopServicesPolling() {
        monitorSession.withdrawFeature(.services)
        featurePollCoordinator.stop(feature: .services)
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    /// A screen wants live services (the Services list, an open service detail or the full Alerts list).
    /// The poll runs while any owner holds it, so a screen that leaves after the next one appeared cannot
    /// stop it. Starting a poll that already runs changes nothing.
    func requestServicesPolling(owner: String) {
        _ = servicesPollOwners.add(owner)
        startServicesPolling()
    }

    func releaseServicesPolling(owner: String) {
        if servicesPollOwners.remove(owner) {
            stopServicesPolling()
        }
    }

    func startAlertsPolling() {
        monitorSession.requestFeature(.alerts)
        let serverID = hostConfig.id
        featurePollCoordinator.start(
            feature: .alerts,
            configuredPollInterval: { self.configuredPollInterval },
            serverPollInterval: { self.hostConfig.pollIntervalSeconds },
            canContinue: { self.featurePollMayContinue(.alerts, on: serverID) },
            poll: { await self.refreshAlertsForPolling() }
        )
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    func stopAlertsPolling() {
        monitorSession.withdrawFeature(.alerts)
        featurePollCoordinator.stop(feature: .alerts)
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    /// A screen wants live alerts (the Overview disclosure or the full list). The poll runs while any
    /// owner holds it, and the journal is read deeply only while one does.
    func requestAlertsPolling(owner: String) {
        if alertsPollOwners.add(owner) {
            startAlertsPolling()
        }
        alertsExpanded = true
    }

    func releaseAlertsPolling(owner: String) {
        if alertsPollOwners.remove(owner) {
            stopAlertsPolling()
        }
        alertsExpanded = !alertsPollOwners.isEmpty
    }

    func refreshAlertsForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshAlertsNow()
    }

    @discardableResult
    func refreshAlertsNow() async -> FeaturePollCoordinator.PollResult {
        if isDemoMode {
            alertsCheck = AlertsCheckStatus(lastSuccess: .now, windowMinutes: hostConfig.alertLookbackMinutes)
            return .success()
        }
        guard connectionState == .connected else { return .skipped }
        let host = hostConfig
        let serverID = host.id
        let lookbackMinutes = host.alertLookbackMinutes
        let useRoot = journalUseRoot
        alertsChecksInFlight += 1
        alertsCheck.isChecking = true
        defer {
            alertsChecksInFlight = max(0, alertsChecksInFlight - 1)
            if selectedServerID == serverID { alertsCheck.isChecking = alertsChecksInFlight > 0 }
        }
        // Alerts are judged against the service list, so each check reads it first.
        let listingFailure: String?
        switch await refreshServices() {
        case .success:
            // A systemd host always lists services: an empty list is a failed read, not a healthy server.
            listingFailure = services.isEmpty ? "The server returned no services." : nil
        case .failure(let message, _):
            listingFailure = "The service list could not be read. \(message)"
        case .skipped:
            return .skipped
        }
        // Without a listing the journal is still read, because a broken systemd is when its errors matter most.
        // The check counts as failed, and nothing is said about services.
        let hasListing = listingFailure == nil
        let servicesSnapshot = services
        do {
            let now = Date()
            // Fetch fewer lines when Alerts tab isn't visible — reduces SSH payload + parse time.
            let lineCount = alertsExpanded ? 400 : 50
            let events = try await monitoringService.fetchRecentLogs(
                host: host,
                minutesBack: lookbackMinutes,
                lines: lineCount,
                useRoot: useRoot
            )
            guard mayApplyResult(for: serverID) else { return .skipped }
            let historySnapshot = alertHistoryByServerID[serverID] ?? [:]
            let retentionSeconds = alertRetentionSeconds
            let alertEngine = alertEngine

            let result = await Task.detached(priority: .userInitiated) {
                    var history = historySnapshot
                    let incomingAlerts = alertEngine.aggregateAlerts(
                        events: events,
                        services: servicesSnapshot,
                        lookbackMinutes: lookbackMinutes
                    ).filter { hasListing || $0.serviceName == nil }
                    var newKeys = Set<String>()

                    func serviceState(for name: String?) -> ServiceState {
                        guard let name,
                            let match = servicesSnapshot.first(where: { $0.name == name })
                        else { return .other("inactive") }
                        return match.state
                    }

                    for alert in incomingAlerts {
                        let key = Self.alertKey(for: alert)
                        newKeys.insert(key)
                        if var existing = history[key] {
                            existing.lastSeen = max(existing.lastSeen, alert.lastSeen)
                            existing.firstSeen = min(existing.firstSeen, alert.firstSeen)
                            existing.occurrenceCount = max(existing.occurrenceCount, alert.occurrenceCount)
                            existing.currentServiceState = alert.currentServiceState
                            existing.severity = Self.maxSeverity(existing.severity, alert.severity)
                            existing.timestamp = alert.timestamp
                            existing.message = alert.message
                            existing.title = alert.title
                            existing.rawLog = alert.rawLog
                            existing.relatedLogs = alert.relatedLogs
                            existing.category = alert.category
                            history[key] = existing
                        } else {
                            history[key] = alert
                        }
                    }

                    let windowStart = now.addingTimeInterval(-Double(lookbackMinutes) * 60)
                    for (key, var alert) in history {
                        if let serviceName = alert.serviceName {
                            if hasListing { alert.currentServiceState = serviceState(for: serviceName) }
                        } else if !newKeys.contains(key), alert.lastSeen < windowStart {
                            // Inside the window it may only have been pushed out by the line limit.
                            alert.currentServiceState = .other("inactive")
                        }
                        history[key] = alert
                    }

                    let cutoff = now.addingTimeInterval(-retentionSeconds)
                    history = history.filter { _, alert in
                        if alert.isResolved {
                            return alert.lastSeen >= cutoff
                        }
                        return true
                    }

                    let sortedAlerts = history.values.sorted { $0.lastSeen > $1.lastSeen }
                    return AlertsAggregationResult(history: history, alerts: sortedAlerts)
            }.value

            guard mayApplyResult(for: serverID) else { return .skipped }
            alertHistoryByServerID[serverID] = result.history
            alerts = result.alerts
            applyAlertOverridesForSelectedServer(now: now)
            if let listingFailure {
                alertsCheck.failure = listingFailure
                featurePollCoordinator.recordError(.alerts, message: listingFailure)
                return .failure(listingFailure)
            }
            alertsCheck.lastSuccess = Date()
            alertsCheck.windowMinutes = lookbackMinutes
            alertsCheck.failure = nil
            featurePollCoordinator.recordSuccess(.alerts)
            return .success()
        } catch {
            guard mayApplyResult(for: serverID) else { return .skipped }
            let failure = listingFailure ?? error.localizedDescription
            alertsCheck.failure = failure
            featurePollCoordinator.recordError(.alerts, message: failure)
            return .failure(failure)
        }
    }

    /// Same binding as `manageService`: the password goes only to the server its prompt named.
    func enableJournalRoot(password: String, expectedServerID: UUID) async -> Bool {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else { return false }
        if isDemoMode {
            journalUseRoot = true
            return true
        }
        // The server the sudo ticket is primed on; its journal setting is saved by ID after the await.
        let server = hostConfig
        // For passwordless sudo users, skip primeSudoTicket entirely
        if server.passwordlessSudo {
            journalUseRoot = true
            persistJournalUseRoot(true, for: server.id)
            return true
        }
        do {
            try await sshClient.primeSudoTicket(
                on: server, password: password, channel: .ops)
            await sshClient.cacheSudoPassword(for: server, password: password)
            // The live setting belongs to the server on screen, which may have changed during the awaits.
            if hostConfig.id == server.id { journalUseRoot = true }
            persistJournalUseRoot(true, for: server.id)
            return true
        } catch {
            // Ticket priming failed but mark as enabled anyway if sudo appears to work
            // (e.g. first call on a new channel). The caller will surface the error only
            // if we return false.
            return false
        }
    }

    func disableJournalRoot() {
        journalUseRoot = false
        persistJournalUseRoot(false, for: hostConfig.id)
    }

    func persistJournalUseRoot(_ value: Bool, for id: UUID) {
        updateServerFields(id, [.journalUseRoot(value)])
    }

    func fetchServiceLogs(service: String) async -> [LogEvent] {
        if isDemoMode {
            return [
                LogEvent(
                    id: UUID(),
                    timestamp: Date(),
                    category: .system,
                    severity: .info,
                    message: "Started \(service) service",
                    sourceService: "system"
                ),
                LogEvent(
                    id: UUID(),
                    timestamp: Date().addingTimeInterval(-60),
                    category: .service,
                    severity: .info,
                    message: "Configuration loaded",
                    sourceService: service
                )
            ]
        }
        guard connectionState == .connected else { return [] }
        do {
            return try await monitoringService.fetchServiceLogs(
                host: hostConfig, service: service, lines: 50, useRoot: journalUseRoot)
        } catch {
            return []
        }
    }

    /// Get cached sudo password for the current session, or load from Keychain if saved
    func getSudoPassword() async -> String? {
        if isDemoMode { return "demo" }
        if hostConfig.passwordlessSudo { return "" }
        // First check session cache
        if let cached = await sshClient.getCachedSudoPassword(for: hostConfig) {
            return cached
        }
        // Try loading from Keychain if saved during onboarding
        if let keychainID = hostConfig.sudoKeychainID {
            return AppCredentialStore.live.readString(id: keychainID)
        }
        return nil
    }

    func fetchServiceJournal(
        serviceName: String,
        lines: Int = 200,
        minutesBack: Int = 120,
        windowEnd: Date? = nil
    ) async throws -> [String] {
        if isDemoMode {
            return [
                "Oct 10 10:00:00 demo systemd[1]: Starting \(serviceName)...",
                "Oct 10 10:00:01 demo systemd[1]: Started \(serviceName).",
                "Oct 10 10:05:00 demo \(serviceName)[1234]: Processing incoming request...",
                "Oct 10 10:10:00 demo \(serviceName)[1234]: Request handled successfully."
            ]
        }
        guard connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to the server."]
            )
        }
        return try await monitoringService.fetchServiceJournal(
            host: hostConfig,
            serviceName: serviceName,
            lines: lines,
            minutesBack: minutesBack,
            windowEnd: windowEnd,
            useRoot: journalUseRoot
        )
    }

    func fetchServiceDetails(serviceName: String) async throws -> SystemdServiceDetails {
        if isDemoMode {
            // The state follows the simulated row, so the repeated detail reads never contradict it.
            let row = services.first { $0.name == serviceName }
            return SystemdServiceDetails(
                unit: serviceName,
                description: "Demo service",
                loadState: "loaded",
                activeState: row?.activeState ?? "active",
                subState: row?.subState ?? "running",
                unitFileState: "enabled",
                result: "success",
                mainPID: 1234,
                execMainStatus: 0,
                execMainCode: "exited",
                fragmentPath: "/usr/lib/systemd/system/\(serviceName)",
                user: "root",
                activeEnterTimestamp: "Sat 2026-05-31 12:00:00 UTC",
                execMainStartTimestamp: "Sat 2026-05-31 11:59:59 UTC",
                execMainExitTimestamp: nil
            )
        }
        guard connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to the server."]
            )
        }
        return try await monitoringService.fetchServiceDetails(
            host: hostConfig,
            serviceName: serviceName,
            useRoot: journalUseRoot
        )
    }

    /// Reads one frozen interval. A failed or skipped read is `.interrupted`, never an empty period.
    func fetchServiceTimeline(serviceName: String, window: ActivityWindow) async -> ActivityReadOutcome {
        let originServerID = hostConfig.id
        let journalText: String
        if isDemoMode {
            journalText = """
            2026-05-31T12:00:00+0000 systemd[1]: Starting \(serviceName)...
            2026-05-31T12:00:05+0000 systemd[1]: Started \(serviceName).
            """
        } else if connectionState != .connected {
            return .interrupted
        } else {
            do {
                journalText = try await monitoringService.fetchLogExplorer(
                    host: hostConfig,
                    request: LogExplorerRequest(
                        minutesBack: Int((window.end.timeIntervalSince(window.start) / 60).rounded()),
                        lines: 120,
                        severity: nil,
                        service: serviceName,
                        search: nil,
                        windowEnd: window.end
                    ),
                    useRoot: journalUseRoot
                )
            } catch {
                return .interrupted
            }
        }
        // The server may have changed while the read ran; its journal then belongs to the old server.
        guard originServerID == hostConfig.id else { return .interrupted }

        return .loaded(ServiceIncidentTimelinePolicy.merge(
            journalLines: journalText,
            actionTranscripts: recentActionTranscripts(for: serviceName, serverID: originServerID, window: window, limit: 12),
            window: demoAwareWindow(window, isDemo: isDemoMode),
            maxEntries: 24
        ))
    }

    /// Demo journal lines carry fixed 2026 dates, so the demo list is not narrowed by the live interval.
    private func demoAwareWindow(_ window: ActivityWindow, isDemo: Bool) -> ActivityWindow? {
        isDemo ? nil : window
    }

    /// Demo listings have no server to re-read, so an action moves the simulated row itself.
    private func applySimulatedServiceState(_ serviceName: String, action: ServiceAction) {
        guard let simulated = ServicesListingPolicy.simulatedActiveState(forAction: action.rawValue),
              let index = services.firstIndex(where: { $0.name == serviceName }) else { return }
        let old = services[index]
        let state: ServiceState = simulated.active == "active" ? .running : .stopped
        services[index] = ServiceInfo(
            id: old.id, name: old.name, description: old.description, loadState: old.loadState,
            activeState: simulated.active, subState: simulated.sub, state: state
        )
    }

    @discardableResult
    func refreshServices() async -> FeaturePollCoordinator.PollResult {
        if isDemoMode {
            // Demo listings are simulated: the rows count as listed now.
            lastServicesListed = Date()
            lastServicesUpdated = lastServicesListed
            hasServiceListing = true
            return .success()
        }
        if connectionState == .disconnected || connectionState == .connecting {
            servicesError = nil
            return .skipped
        }
        servicesError = nil
        let host = hostConfig
        do {
            let fetchedServices = try await monitoringService.fetchServices(host: host)
            guard mayApplyResult(for: host.id) else { return .skipped }
            services = fetchedServices
            hasServiceListing = true
            updateServiceShortcutCatalog(for: host.id, services: services)
            servicesError = nil
            lastServicesUpdated = Date()
            lastServicesListed = lastServicesUpdated
            featurePollCoordinator.recordSuccess(.services, at: lastServicesUpdated ?? .now)
            if case .error = connectionState {
                connectionState = .connected
            }
            return .success(lastServicesUpdated ?? .now)
        } catch {
            guard mayApplyResult(for: host.id) else { return .skipped }
            // This poll also runs while the connection shows an error; a host-key failure stops it
            // with everything else instead of alerting again every interval.
            if stopForHostKeyFailure(error, serverID: host.id) { return .skipped }
            servicesError = error.localizedDescription
            hasServiceListing = false
            lastServicesUpdated = Date()
            featurePollCoordinator.recordError(.services, message: error.localizedDescription, at: lastServicesUpdated ?? .now)
            return .failure(error.localizedDescription, lastServicesUpdated ?? .now)
        }
    }

    func refreshServicesForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshServices()
    }

    // MARK: - Actions (Service, Process, Power)

    /// Runs only on the server the confirmation named: `expectedServerID` is checked on entry and again right before
    /// the command is sent, so a server switch during the sudo lookup or any await sends nothing (issue #26 item 33).
    func manageService(_ serviceName: String, action: ServiceAction, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            applySimulatedServiceState(serviceName, action: action)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: action.command(for: serviceName),
                    privilege: action.requiresSudo ? "sudo" : "user",
                    summary: "Simulated success",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
            )
            return .success("simulated success")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        let command = action.command(for: serviceName)
        let startedAt = Date()
        let shouldUseSudo = action.requiresSudo && (hostConfig.passwordlessSudo || sudoPassword?.isEmpty == false)
        do {
            let res = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(
                    command,
                    timeout: 30,
                    privilege: shouldUseSudo ? .sudo : .user,
                    readOnly: action == .status
                ),
                sudoPassword: shouldUseSudo ? (sudoPassword ?? "") : nil
            )
            if action.refreshesServices {
                Task { await refreshServices() }
            }
            triggerHaptic(.success)
            let trimmed = res.trimmingCharacters(in: .whitespacesAndNewlines)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: shouldUseSudo ? "sudo" : "user",
                    summary: trimmed.isEmpty ? "Done" : ActionTranscriptFormatter.sanitize(trimmed, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(trimmed),
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .success(trimmed.isEmpty ? "Done" : trimmed)
        } catch {
            triggerHaptic(.error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: shouldUseSudo ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .failure(error.localizedDescription)
        }
    }

    /// Same binding as `manageService`: nothing is sent unless `expectedServerID` is still the active server.
    func killProcess(pid: Int, signal: ProcessSignal = .term, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        if isDemoMode {
             try? await Task.sleep(nanoseconds: 500_000_000)
             triggerHaptic(.success)
             appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: "kill \(signal.flag) \(pid)",
                    privilege: "sudo",
                    summary: "Simulated kill",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
             )
             return .success("Killed \(pid)")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        do {
            let base = "kill \(signal.flag) \(pid)"
            let hasSudo = hostConfig.passwordlessSudo || !(sudoPassword?.isEmpty ?? true)
            let startedAt = Date()
            _ = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(
                    base,
                    timeout: 15,
                    privilege: hasSudo ? .sudo : .user
                ),
                sudoPassword: hasSudo ? (sudoPassword ?? "") : nil
            )
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: base,
                    privilege: hasSudo ? "sudo" : "user",
                    summary: "Killed \(pid)",
                    evidence: "signal \(signal.flag) sent",
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .success("Killed \(pid)")
        } catch {
            triggerHaptic(.error)
            let base = "kill \(signal.flag) \(pid)"
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: base,
                    privilege: (hostConfig.passwordlessSudo || !(sudoPassword?.isEmpty ?? true)) ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: Date(),
                    duration: 0
                )
            )
            return .failure(error.localizedDescription)
        }
    }

    /// Runs only on the server the confirmation named: `expectedServerID` is checked when the target is resolved
    /// and again immediately before the command is sent (D55), so a server switch during any await sends nothing.
    func serverPowerAction(_ action: ServerPowerAction, expectedServerID: UUID, sudoPassword: String) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "Simulated \(action.displayName)",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
            )
            return .success("\(action.displayName) initiated")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        do {
            let startedAt = Date()
            _ = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(action.command, timeout: 15, privilege: .sudo),
                sudoPassword: sudoPassword
            )
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "\(action.displayName) initiated",
                    evidence: "remote command accepted",
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            // The user may have opened another server while the command ran: that session is not ours to close.
            if action == .reboot || action == .shutdown, hostConfig.id == expectedServerID { disconnect() }
            return .success("\(action.displayName) initiated")
        } catch let lost as RemoteCommandOutcomeUnknown where lost.connectionDropped {
            // Sent, then the connection dropped: how a power action that took effect ends (D46). A rejected sudo
            // password, a command never sent, or a timed-out answer (outcome unknown) is an error below.
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "\(action.displayName) initiated (disconnect expected)",
                    evidence: ActionTranscriptFormatter.sanitize(lost.localizedDescription),
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0
                )
            )
            if hostConfig.id == expectedServerID { disconnect() }
            return .success("\(action.displayName) initiated (disconnected)")
        } catch {
            triggerHaptic(.error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: Date(),
                    duration: 0
                )
            )
            return .failure(error.localizedDescription)
        }
    }

}
