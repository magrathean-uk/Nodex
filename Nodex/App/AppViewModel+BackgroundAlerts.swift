//
//  AppViewModel+BackgroundAlerts.swift
//  Nodex
//
//  Background health alerting: a BGAppRefreshTask wake cycle probes each
//  opted-in server from the phone (TCP reachability, public-URL HTTP checks —
//  these work while the device is locked) and opportunistically runs on-host
//  rules over SSH when credentials are readable, i.e. only while the device is
//  unlocked. SSH credentials stay in the WhenUnlockedThisDeviceOnly Keychain
//  tier; this feature must never weaken that. A locked device yields fewer
//  findings, never false ones.
//

import BackgroundTasks
import Foundation
import NodexCore
import SwiftUI
import os

private let logger = Logger.lifecycle

extension AppViewModel {
    static let backgroundHealthCheckTaskID = "com.magrathean.nodexApp.healthcheck"

    private static let backgroundRunTimeBudget: TimeInterval = 22
    private static let reachabilityTimeout: TimeInterval = 8
    private static let httpProbeTimeout: TimeInterval = 8

    // MARK: - Configuration

    enum BackgroundAlertsToggleResult: Equatable {
        case applied
        case authorizationDenied
        case unsupportedServer
    }

    func isBackgroundAlertsEnabled(for serverID: UUID?) -> Bool {
        guard let serverID else { return false }
        return BackgroundAlertStore.isEnabled(serverID: serverID)
    }

    /// Enables or disables background alerts for one server. The result
    /// distinguishes a notification-permission denial from an unsupported
    /// server (demo / no selection) so the UI can explain the right reason
    /// instead of blaming permissions for everything.
    @discardableResult
    func setBackgroundAlerts(enabled: Bool, for serverID: UUID?) async -> BackgroundAlertsToggleResult {
        guard let serverID, serverID != Self.demoServerConfig.id else { return .unsupportedServer }
        if enabled {
            guard await NotificationService.shared.requestAuthorization() else { return .authorizationDenied }
        }
        BackgroundAlertStore.setEnabled(enabled, serverID: serverID)
        if !enabled { await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date()) }
        await syncWidgetExpectedCount()
        scheduleBackgroundHealthCheck()
        return .applied
    }

    /// Tells the widget how many existing servers are opted in, so it can count unchecked ones.
    func syncWidgetExpectedCount() async {
        guard !isDemoMode else { return }
        let known = Set(servers.map(\.id))
        let expected = BackgroundAlertStore.loadConfig().serverIDs.filter(known.contains).count
        await HealthWidgetCacheWriter.shared.setExpectedServerCount(expected)
    }

    var backgroundAlertsLastRunAt: Date? {
        BackgroundAlertStore.loadState().lastRunAt
    }

    /// When THIS server was last actually probed (nil if a budget-limited cycle
    /// never reached it), distinct from the global cycle time.
    func backgroundAlertsLastCheck(for serverID: UUID?) -> Date? {
        guard let serverID else { return nil }
        return BackgroundAlertStore.loadState().lastCheckedAt[serverID]
    }

    // MARK: - Scheduling

    func scheduleBackgroundHealthCheck() {
        guard !BackgroundAlertStore.loadConfig().serverIDs.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundHealthCheckTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundHealthCheckTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Expected on simulator and in UI tests; harmless to log and move on.
            logger.info("Background health check scheduling unavailable: \(error.localizedDescription)")
        }
    }

    // MARK: - One wake cycle

    func runBackgroundHealthCheck() async {
        // Re-arm first so a failure anywhere below never kills the chain.
        scheduleBackgroundHealthCheck()

        // Without the persistent store the server list is empty: every configured
        // server would look stale and be pruned, and SSHClient refuses to connect.
        guard modelContext != nil else {
            logger.info("Background health check skipped: persistent store unavailable")
            return
        }

        let config = BackgroundAlertStore.loadConfig()
        // The widget cache keeps rows only for servers that are still opted in.
        if !isDemoMode { await HealthWidgetCacheWriter.shared.retainOnly(serverIDs: Set(config.serverIDs), at: Date()) }
        if !isDemoMode { await syncWidgetExpectedCount() }
        guard !config.serverIDs.isEmpty, !isDemoMode else { return }
        guard await ExternalProbe.isNetworkAvailable() else {
            logger.info("Background health check skipped: no network path")
            return
        }

        let started = Date()
        var staleServerIDs: Set<UUID> = []

        // One widget reload for the whole run, however many rows it writes; the rows are
        // durable as each check completes, and this also fires if the run is cut short.
        await HealthWidgetCacheWriter.shared.beginBatch()
        defer { Task { await HealthWidgetCacheWriter.shared.endBatch() } }

        // A short run reaches the servers checked least recently first, so the budget does
        // not always skip the same ones.
        let ordered = BackgroundCheckOrder.order(
            config.serverIDs, lastCheckedAt: BackgroundAlertStore.loadState().lastCheckedAt)
        for serverID in ordered {
            guard !Task.isCancelled, Date().timeIntervalSince(started) < Self.backgroundRunTimeBudget else { break }
            guard let host = servers.first(where: { $0.id == serverID }) else {
                staleServerIDs.insert(serverID)
                await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date())
                BackgroundAlertStore.update { state in
                    state.firing[serverID] = nil
                    state.recentlyRecovered[serverID] = nil
                    state.overrides[serverID] = nil
                    state.lastCheckedAt[serverID] = nil
                }
                continue
            }
            guard BackgroundAlertStore.isEnabled(serverID: serverID) else { continue }

            let now = Date()
            let rules = HealthRuleStorage.load(for: serverID).filter(\.enabled)
            let plan = BackgroundProbePlanner.plan(for: rules)

            var probe = await ExternalProbe.tcpProbe(
                host: host.hostname, port: host.port, timeout: Self.reachabilityTimeout)
            guard !Task.isCancelled else { return }
            if probe != .connected, probe.judgesServer {
                // One retry guards against a transient blip becoming a page.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                probe = await ExternalProbe.tcpProbe(
                    host: host.hostname, port: host.port, timeout: Self.reachabilityTimeout)
                guard !Task.isCancelled else { return }
            }
            // A DNS or routing fault on the phone's side is not a reading of the
            // server: its firing state, widget row and last-check time stay as they
            // were. No retry above, so such a server barely uses the run budget.
            guard probe.judgesServer else {
                logger.info("Background health check: server not checked, name or route unavailable from this device")
                continue
            }
            let reachable = probe == .connected

            var httpResults: [String: Bool] = [:]
            if reachable, !plan.externalHTTPProbes.isEmpty {
                httpResults = await Self.probeExternalHTTP(plan.externalHTTPProbes)
                guard !Task.isCancelled else { return }
            }

            var onHostFacts: HealthFacts?
            var onHostCoverage: BackgroundFactCoverage = .none
            if reachable, !plan.onHostRules.isEmpty {
                // On a locked device the Keychain read inside SSH auth fails
                // and this falls through to phone-side facts only. Never
                // prompt, never weaken the credential tier.
                if let gathered = try? await monitoringService.fetchBackgroundHostFacts(
                    host: host, rules: plan.onHostRules) {
                    guard !Task.isCancelled else { return }
                    onHostFacts = gathered.facts
                    onHostCoverage = gathered.coverage
                }
            }

            var evaluation = BackgroundCheckEvaluator.evaluate(
                serverDisplayName: host.displayName,
                rules: rules,
                plan: plan,
                outcome: BackgroundProbeOutcome(sshReachable: reachable, httpResults: httpResults),
                onHostFacts: onHostFacts,
                onHostCoverage: onHostCoverage,
                firing: AlertReNotificationPolicy.firingSeverities(
                    BackgroundAlertStore.loadState().firing[serverID] ?? [:])
            )
            // Say how the dial failed. Only the message changes: the finding's ID and
            // title identify the firing alert across cycles.
            if let message = probe.failureMessage(serverName: host.displayName) {
                for index in evaluation.findings.indices
                where evaluation.findings[index].ruleID == BackgroundReachabilityRule.ruleID {
                    evaluation.findings[index].message = message
                }
            }
            // Read the persisted state now, after the awaits, so a Snooze tapped
            // during the probes is seen by this decision.
            let (stamp, seenState) = BackgroundAlertStore.beginEvaluation()
            let seenOverrides = seenState.overrides[serverID] ?? [:]
            let decision = AlertDeliveryPolicy.decide(
                findings: evaluation.findings,
                previouslyFiring: seenState.firing[serverID] ?? [:],
                overrides: seenOverrides,
                skippedRuleIDs: evaluation.skippedRuleIDs,
                recentlyRecovered: seenState.recentlyRecovered[serverID] ?? [:],
                now: now
            )
            guard !Task.isCancelled else { return }

            // Publish this completed check to the widget cache before delivery can suspend. A
            // cancelled, unreached or budget-skipped server never gets here, so its old row keeps
            // its old time.
            await publishWidgetRow(
                host: host, checkedAt: now,
                outcome: BackgroundProbeOutcome(sshReachable: reachable, httpResults: httpResults),
                findings: evaluation.findings, skippedRuleIDs: evaluation.skippedRuleIDs,
                firing: decision.newFiring)

            // Per finding: post (or clear), then persist that finding's firing
            // change; the state is re-read before each post (see deliver).
            await BackgroundAlertStore.deliver(
                serverID: serverID, decision: decision, seenOverrides: seenOverrides,
                notifyRecoveries: config.notifyRecoveries,
                isCancelled: { Task.isCancelled }, stamp: stamp,
                post: {
                    await NotificationService.shared.postAlert(
                        serverID: serverID, serverName: host.displayName, finding: $0)
                },
                clearDelivered: {
                    NotificationService.shared.clearDelivered(serverID: serverID, findingIDs: $0)
                },
                postRecovery: {
                    await NotificationService.shared.postRecovery(
                        serverID: serverID, serverName: host.displayName, alert: $0)
                })
            guard !Task.isCancelled else { return }
        }

        guard !Task.isCancelled else { return }
        // Remove only the stale IDs from the configuration as it is now: the user
        // may have toggled a server while this run was probing.
        if !staleServerIDs.isEmpty { BackgroundAlertStore.removeServers(staleServerIDs) }

        BackgroundAlertStore.update { $0.lastRunAt = Date() }
        logger.info("Background health check completed")
    }

    /// Publishes one completed check, unless the server was opted out, deleted or re-pointed (host,
    /// port or user) while it was probing: a result for an endpoint the user no longer has must not
    /// become that server's row.
    private func publishWidgetRow(
        host: HostConfig, checkedAt: Date, outcome: BackgroundProbeOutcome,
        findings: [HealthFinding], skippedRuleIDs: Set<UUID>, firing: [String: FiringAlert]
    ) async {
        guard BackgroundAlertStore.isEnabled(serverID: host.id),
            let current = servers.first(where: { $0.id == host.id }),
            current.hostname == host.hostname, current.port == host.port, current.username == host.username
        else { return }
        await HealthWidgetCacheWriter.shared.upsert(
            row: HealthWidgetRow.make(
                serverID: host.id, checkedAt: checkedAt, outcome: outcome,
                findings: findings, skippedRuleIDs: skippedRuleIDs, firing: firing))
    }

    private static func probeExternalHTTP(_ probes: [ExternalHTTPProbe]) async -> [String: Bool] {
        await withTaskGroup(of: (String, Bool).self) { group in
            for probe in probes {
                group.addTask {
                    (probe.name, await ExternalProbe.httpHealthy(
                        urlString: probe.url, timeout: Self.httpProbeTimeout))
                }
            }
            var results: [String: Bool] = [:]
            for await (name, healthy) in group {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return [:]
                }
                results[name] = healthy
            }
            return results
        }
    }

    // MARK: - Foreground catch-up

    /// Once the app is active and connected, re-evaluates the current server's
    /// rules through the same delivery policy WITHOUT posting notifications.
    /// Clears delivered notifications for recovered findings and lets
    /// acknowledgements expire. A fault first seen here is not recorded as
    /// notified, so the next background check still posts it.
    func reconcileBackgroundAlertsWhenConnected() {
        // Every activation, launch included, records the opted-in count. Zero counts too: no background check is
        // ever scheduled then, so nothing else would create the file the widget reads.
        Task { await syncWidgetExpectedCount() }
        let serverID = hostConfig.id
        guard !isDemoMode, BackgroundAlertStore.isEnabled(serverID: serverID) else { return }
        Task { [weak self] in
            for _ in 0..<30 {
                guard let self, self.isSceneActive else { return }
                if self.connectionState == .connected {
                    await self.reconcileBackgroundAlerts(for: serverID)
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func reconcileBackgroundAlerts(for serverID: UUID) async {
        guard connectionState == .connected, hostConfig.id == serverID else { return }
        let rules = HealthRuleStorage.load(for: serverID).filter(\.enabled)
        guard !rules.isEmpty else { return }

        guard let outcome = await evaluateHealthRulesOutcome(rules) else { return }
        guard !Task.isCancelled, connectionState == .connected, hostConfig.id == serverID else { return }
        // The state can say connected before the server has answered (a resume assumes it), so a probe
        // that failed proves nothing: not even a stored "unreachable" alert may recover from it.
        guard !outcome.unevaluated.contains(where: { $0.reason == .probeFailed || $0.reason == .notConnected })
        else { return }
        // Only rules whose reading was actually gathered are reconciled; an unevaluated rule keeps its
        // stored state instead of firing or recovering from empty defaults (#34).
        let evaluated = rules.filter { outcome.evaluatedRuleIDs.contains($0.id) }
        // A service rule is only judged from a successful service listing; without one it stays
        // as it was (the list is empty before the first fetch and after a failed one).
        BackgroundAlertStore.reconcileForeground(
            serverID: serverID, rules: evaluated, findings: outcome.findings, hasServiceListing: hasServiceListing,
            unevaluatedRuleIDs: Set(outcome.unevaluated.map(\.ruleID)),
            clearDelivered: { NotificationService.shared.clearDelivered(serverID: serverID, findingIDs: $0) })
    }
}
