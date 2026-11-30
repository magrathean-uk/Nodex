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
        scheduleBackgroundHealthCheck()
        return .applied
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
        guard !config.serverIDs.isEmpty, !isDemoMode else { return }
        guard await ExternalProbe.isNetworkAvailable() else {
            logger.info("Background health check skipped: no network path")
            return
        }

        let started = Date()
        var staleServerIDs: Set<UUID> = []

        for serverID in config.serverIDs {
            guard !Task.isCancelled, Date().timeIntervalSince(started) < Self.backgroundRunTimeBudget else { break }
            guard let host = servers.first(where: { $0.id == serverID }) else {
                staleServerIDs.insert(serverID)
                BackgroundAlertStore.update { state in
                    state.firing[serverID] = nil
                    state.overrides[serverID] = nil
                    state.lastCheckedAt[serverID] = nil
                }
                continue
            }

            let now = Date()
            let rules = HealthRuleStorage.load(for: serverID).filter(\.enabled)
            let plan = BackgroundProbePlanner.plan(for: rules)

            var reachable = await ExternalProbe.tcpReachable(
                host: host.hostname, port: host.port, timeout: Self.reachabilityTimeout)
            guard !Task.isCancelled else { return }
            if !reachable {
                // One retry guards against a transient blip becoming a page.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                reachable = await ExternalProbe.tcpReachable(
                    host: host.hostname, port: host.port, timeout: Self.reachabilityTimeout)
                guard !Task.isCancelled else { return }
            }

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

            let evaluation = BackgroundCheckEvaluator.evaluate(
                serverDisplayName: host.displayName,
                rules: rules,
                plan: plan,
                outcome: BackgroundProbeOutcome(sshReachable: reachable, httpResults: httpResults),
                onHostFacts: onHostFacts,
                onHostCoverage: onHostCoverage
            )
            // Read the persisted state now, after the awaits, so a Snooze tapped
            // during the probes is seen by this decision.
            let seenState = BackgroundAlertStore.loadState()
            let seenOverrides = seenState.overrides[serverID] ?? [:]
            let decision = AlertDeliveryPolicy.decide(
                findings: evaluation.findings,
                previouslyFiring: seenState.firing[serverID] ?? [:],
                overrides: seenOverrides,
                skippedRuleIDs: evaluation.skippedRuleIDs,
                now: now
            )
            guard !Task.isCancelled else { return }

            // Persist firing state BEFORE posting: a cancellation after a post
            // must not lose it, or the next cycle would post the alert again.
            BackgroundAlertStore.applyEvaluation(
                serverID: serverID, decision: decision,
                seenOverrides: seenOverrides, checkedAt: Date())

            for finding in decision.notify {
                await NotificationService.shared.postAlert(
                    serverID: serverID, serverName: host.displayName, finding: finding)
                guard !Task.isCancelled else { return }
            }
            if !decision.recovered.isEmpty {
                NotificationService.shared.clearDelivered(
                    serverID: serverID, findingIDs: Array(decision.recovered.keys))
                if config.notifyRecoveries {
                    for alert in decision.recovered.values where alert.severity != .info {
                        await NotificationService.shared.postRecovery(
                            serverID: serverID, serverName: host.displayName, alert: alert)
                        guard !Task.isCancelled else { return }
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }
        if !staleServerIDs.isEmpty {
            var updated = config
            updated.serverIDs.removeAll(where: staleServerIDs.contains)
            BackgroundAlertStore.saveConfig(updated)
        }

        BackgroundAlertStore.update { $0.lastRunAt = Date() }
        logger.info("Background health check completed")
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
    /// rules through the same delivery policy WITHOUT posting notifications —
    /// the app UI is the alert surface now. Clears delivered notifications for
    /// recovered findings and lets acknowledgements expire.
    func reconcileBackgroundAlertsWhenConnected() {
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

        let findings = await evaluateHealthRules(rules)
        guard !Task.isCancelled, connectionState == .connected, hostConfig.id == serverID else { return }
        let seenState = BackgroundAlertStore.loadState()
        let seenOverrides = seenState.overrides[serverID] ?? [:]
        let decision = AlertDeliveryPolicy.decide(
            findings: findings,
            previouslyFiring: seenState.firing[serverID] ?? [:],
            overrides: seenOverrides,
            now: .now
        )
        if !decision.recovered.isEmpty {
            NotificationService.shared.clearDelivered(
                serverID: serverID, findingIDs: Array(decision.recovered.keys))
        }
        BackgroundAlertStore.applyEvaluation(
            serverID: serverID, decision: decision, seenOverrides: seenOverrides, checkedAt: nil)
    }
}
