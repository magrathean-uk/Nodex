import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func startAlertsPolling() {
        monitorSession.requestFeature(.alerts)
        let serverID = hostConfig.id
        featurePollCoordinator.start(
            feature: .alerts,
            interval: { PollingCadencePolicy.alertsInterval(self.pollingPolicyInput) },
            canContinue: { self.featurePollMayContinue(.alerts, on: serverID) },
            poll: { _ = await self.refreshAlertsForPolling() }
        )
    }

    func stopAlertsPolling() {
        monitorSession.withdrawFeature(.alerts)
        featurePollCoordinator.stop(feature: .alerts)
    }

    /// A screen wants live alerts (the Overview disclosure or the full list). The poll runs while any
    /// owner holds it.
    func requestAlertsPolling(owner: String) {
        if alertsPollOwners.add(owner) {
            startAlertsPolling()
        }
    }

    func releaseAlertsPolling(owner: String) {
        if alertsPollOwners.remove(owner) {
            stopAlertsPolling()
        }
    }

    /// The time between two reads of the journal while alerts are on screen.
    private var alertsReadInterval: TimeInterval {
        PollingCadencePolicy.alertsInterval(pollingPolicyInput)
    }

    /// Scrolling restarts the poll of a list section. A poll due soon after another read leaves that one standing.
    func refreshAlertsForPolling() async -> FeaturePollCoordinator.PollResult {
        if let lastSuccess = alertsCheck.lastSuccess, !alertsCheck.isDue(after: alertsReadInterval / 2) {
            return .success(lastSuccess)
        }
        return await refreshAlertsNow()
    }

    /// For a section that came on screen, which also happens each time the list scrolls back to it.
    func refreshAlertsIfDue() async {
        guard alertsCheck.isDue(after: alertsReadInterval) else { return }
        await refreshAlertsNow()
    }

    /// Reads the services and the journal now, or joins the read that is already running for this server.
    @discardableResult
    func refreshAlertsNow() async -> FeaturePollCoordinator.PollResult {
        if isDemoMode {
            alertsCheck = AlertsCheckStatus(lastSuccess: .now, windowMinutes: hostConfig.alertLookbackMinutes)
            return .success()
        }
        guard connectionState == .connected else { return .skipped }
        let host = hostConfig
        let useRoot = journalUseRoot
        if let running = alertsRead, running.serverID == host.id, running.useRoot == useRoot {
            return await running.task.value
        }
        let id = UUID()
        let read = AlertsRead(
            id: id, serverID: host.id, useRoot: useRoot,
            task: Task { await self.readAlerts(id: id, host: host, useRoot: useRoot) })
        alertsRead = read
        let result = await read.task.value
        if alertsRead?.id == read.id { alertsRead = nil }
        return result
    }

    /// Whether the read `id` may still say something about the alerts: it is the one that runs now, and journal access
    /// was not switched since it began. A read that another one replaced has an older answer, also when access was
    /// switched back and both read in the same way.
    private func isCurrentAlertsRead(_ id: UUID, serverID: UUID, useRoot: Bool) -> Bool {
        mayApplyResult(for: serverID) && alertsRead?.id == id && journalUseRoot == useRoot
    }

    private func readAlerts(id: UUID, host: HostConfig, useRoot: Bool) async -> FeaturePollCoordinator.PollResult {
        let serverID = host.id
        let lookbackMinutes = host.alertLookbackMinutes
        guard mayApplyResult(for: serverID) else { return .skipped }
        alertsChecksInFlight += 1
        alertsCheck.isChecking = true
        defer {
            // Also after a switch of servers, or the last read of the old one would leave the new one "checking".
            alertsChecksInFlight = max(0, alertsChecksInFlight - 1)
            alertsCheck.isChecking = alertsChecksInFlight > 0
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
        guard connectionState == .connected else { return .skipped }
        let hasListing = listingFailure == nil
        let servicesSnapshot = services
        let sudoPassword = await journalSudoPassword(on: host)
        do {
            let now = Date()
            let lineLimit = 400
            let reading = try await monitoringService.fetchRecentLogs(
                host: host,
                minutesBack: lookbackMinutes,
                lines: lineLimit,
                useRoot: useRoot,
                sudoPassword: sudoPassword,
                failedUnits: servicesSnapshot.filter { $0.state == .failed }.map(\.name)
            )
            // Journal access was switched meanwhile: the read that started with it answers for this server.
            guard isCurrentAlertsRead(id, serverID: serverID, useRoot: useRoot) else { return .skipped }
            let events = reading.events
            let reachedLimit = events.count + reading.unreadableEntries >= lineLimit
            let gaps = AlertsCheckGaps(
                readBackTo: reachedLimit ? events.map(\.timestamp).min() : nil,
                hiddenFromAccount: reading.hiddenFromAccount,
                unreadableEntries: reading.unreadableEntries
            )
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
                        if let existing = history[key], existing.isResolved, !alert.isResolved {
                            // It had recovered: this is a new failure, with a start of its own.
                            var renewed = alert
                            renewed.id = existing.id
                            history[key] = renewed
                        } else if var existing = history[key] {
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

            // Again: another read may have started, and even ended, while this one was put together.
            guard isCurrentAlertsRead(id, serverID: serverID, useRoot: useRoot) else { return .skipped }
            alertHistoryByServerID[serverID] = result.history
            alerts = result.alerts
            alertsCheck.needsSudoPassword = false
            if let listingFailure {
                applyAlertOverridesForSelectedServer()
                alertsCheck.failure = listingFailure
                return .failure(listingFailure)
            }
            alertsCheck.lastSuccess = Date()
            alertsCheck.windowMinutes = lookbackMinutes
            alertsCheck.failure = nil
            alertsCheck.gaps = gaps
            settleAlertOverrides(for: serverID, now: now)
            applyAlertOverridesForSelectedServer()
            return .success()
        } catch {
            guard isCurrentAlertsRead(id, serverID: serverID, useRoot: useRoot) else { return .skipped }
            let needsPassword = useRoot && journalNeedsPassword(after: error, on: host, sent: sudoPassword)
            alertsCheck.needsSudoPassword = needsPassword
            let failure = listingFailure
                ?? (needsPassword ? SudoPasswordPolicy.journalPasswordNotice : error.localizedDescription)
            alertsCheck.failure = failure
            return .failure(failure)
        }
    }

    /// Whether the user has to enter the sudo password before the journal can be read: sudo rejected the one Nodex
    /// used, or Nodex had none and the command failed. A lost connection says nothing about the password.
    private func journalNeedsPassword(after error: Error, on host: HostConfig, sent password: String?) -> Bool {
        if let refusal = error as? SudoRefusal { return SudoPasswordPolicy.passwordCanHelp(refusal.failure) }
        guard password == nil, case .commandFailed? = error as? SSHError else { return false }
        return SudoPasswordPolicy.needsPassword(username: host.username, passwordlessSudo: host.passwordlessSudo)
    }

    /// Same binding as `manageService`: the password goes only to the server its prompt named.
    func enableJournalRoot(password: String, passwordIsTyped: Bool, expectedServerID: UUID) async -> Bool {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else { return false }
        if isDemoMode {
            journalUseRoot = true
            return true
        }
        // The server the sudo ticket is primed on; its journal setting is saved by ID after the await.
        let server = hostConfig
        // There is no password to check for a root login or passwordless sudo.
        if !SudoPasswordPolicy.needsPassword(username: server.username, passwordlessSudo: server.passwordlessSudo) {
            journalUseRoot = true
            persistJournalUseRoot(true, for: server.id)
            return true
        }
        do {
            // An accepted password stays in the session cache, from where every journal read passes it on: sudo
            // keeps its ticket per terminal, and the reads run on two of them.
            try await sshClient.primeSudoTicket(
                on: server, password: password, passwordIsTyped: passwordIsTyped, channel: .ops)
            // The live setting belongs to the server on screen, which may have changed during the awaits.
            if hostConfig.id == server.id { journalUseRoot = true }
            persistJournalUseRoot(true, for: server.id)
            return true
        } catch {
            return false
        }
    }

    func disableJournalRoot() {
        journalUseRoot = false
        alertsCheck.needsSudoPassword = false
        persistJournalUseRoot(false, for: hostConfig.id)
    }

    func persistJournalUseRoot(_ value: Bool, for id: UUID) {
        updateServerFields(id, [.journalUseRoot(value)])
    }

    /// One page of a service's journal, read only from the server its sheet was opened for.
    func fetchServiceJournal(
        serviceName: String,
        expectedServerID: UUID,
        lines: Int = 200,
        minutesBack: Int = 120,
        windowEnd: Date? = nil
    ) async throws -> ServiceJournalPage {
        let host = hostConfig
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: host.id) else {
            throw NSError(
                domain: "Nodex",
                code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey: "The active server changed. Open the journal again from its service."
                ]
            )
        }
        if isDemoMode {
            return ServiceJournalPage(
                raw: """
                2026-05-31T12:00:00+0000 demo systemd[1]: Starting \(serviceName)...
                2026-05-31T12:00:01+0000 demo systemd[1]: Started \(serviceName).
                2026-05-31T12:05:00+0000 demo \(serviceName)[1234]: Processing incoming request...
                2026-05-31T12:10:00+0000 demo \(serviceName)[1234]: Request handled successfully.
                """,
                limit: lines
            )
        }
        guard connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to the server."]
            )
        }
        let useRoot = journalUseRoot
        return try await monitoringService.fetchServiceJournal(
            host: host,
            serviceName: serviceName,
            lines: lines,
            minutesBack: minutesBack,
            windowEnd: windowEnd,
            useRoot: useRoot,
            sudoPassword: await journalSudoPassword(on: host)
        )
    }
}
