//
//  AppViewModel+BackgroundAlerts.swift
//  Nodex
//
//  Background health alerting: a BGAppRefreshTask wake cycle probes each
//  opted-in server from the phone (SSH reachability, public-URL HTTP checks;
//  these work while the device is locked) and opportunistically runs on-host
//  rules over SSH when credentials are readable, i.e. only while the device is
//  unlocked. SSH credentials stay in the WhenUnlockedThisDeviceOnly Keychain
//  tier; this feature must never weaken that. A locked device yields fewer
//  findings, never false ones.
//

import BackgroundTasks
import CryptoKit
import Foundation
import NodexCore
import SwiftUI
import UIKit
import os

private let logger = Logger.lifecycle

/// One server's check, with the address and rules it had when the check began.
private struct BackgroundCheckTarget: Sendable {
    let host: HostConfig
    let rules: [HealthRule]
    let plan: BackgroundProbePlan
    let startedAt: Date
}

/// What was read for one server after it answered. Empty when its rules were not reached.
private struct BackgroundServerReading: Sendable {
    var httpResults: [String: Bool] = [:]
    var onHostFacts: HealthFacts?
    var onHostCoverage: BackgroundFactCoverage = .none
    var signIn: BackgroundSignInOutcome = .notKnown
    /// Set only when this check met the refusal itself, not when it was already known.
    var signInFailure: SSHError?
}

private enum BackgroundCheckStep: Sendable {
    case dialled(BackgroundCheckTarget, BackgroundDialOutcome)
    case measured(BackgroundCheckTarget, BackgroundServerReading)
}

extension AppViewModel {
    static let backgroundHealthCheckTaskID = "com.magrathean.nodexApp.healthcheck"

    private nonisolated static let reachabilityTimeout: TimeInterval = 8
    private nonisolated static let httpProbeTimeout: TimeInterval = 8
    private nonisolated static let onHostFactsTimeout: TimeInterval = 10
    private static let leadAttemptsKey = "com.nodex.backgroundAlerts.leadAttempts"

    // MARK: - Configuration

    enum BackgroundAlertsToggleResult: Equatable {
        case applied
        /// Saved, but iOS did not accept the background request, so no check is scheduled yet.
        case notScheduled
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
        let scheduled = scheduleBackgroundHealthCheck()
        return enabled && !scheduled ? .notScheduled : .applied
    }

    /// After a server was deleted: its alerts, their state and its widget row go with it.
    func forgetBackgroundAlerts(for serverID: UUID) {
        BackgroundAlertStore.removeServers([serverID])
        scheduleBackgroundHealthCheck()
        Task {
            await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date())
            await syncWidgetExpectedCount()
        }
    }

    /// The user's own connection to the server signed in, so background checks may do so again.
    func backgroundSignInWorked(for serverID: UUID) {
        NotificationService.shared.clearDelivered(
            serverID: serverID, findingIDs: BackgroundAlertStore.signInWorked(serverID: serverID))
    }

    /// True when the server's address only works on its own network or VPN, so that its silence is not an outage.
    func backgroundChecksDependOnNetwork(for serverID: UUID?) -> Bool {
        guard let server = servers.first(where: { $0.id == serverID }) else { return false }
        return !BackgroundProbePlanner.isPublicHost(server.hostname)
    }

    func alertsWhenPrivateHostIsSilent(for serverID: UUID?) -> Bool {
        serverID.map { BackgroundAlertStore.alertsWhenPrivateHostIsSilent(serverID: $0) } ?? false
    }

    func setAlertsWhenPrivateHostIsSilent(_ enabled: Bool, for serverID: UUID?) {
        guard let serverID else { return }
        BackgroundAlertStore.setAlertsWhenPrivateHostIsSilent(enabled, serverID: serverID)
    }

    /// Why no alert can appear although alerts are on, or nil when iOS shows them.
    static func backgroundNotificationProblem() async -> String? {
        await NotificationService.shared.mayPost()
            ? nil : "Notifications are off. Allow them for Nodex in iOS Settings."
    }

    /// Why iOS will run no background check at all, or nil when it may run them.
    static var backgroundRefreshProblem: String? {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .denied: return "Background App Refresh is off. Turn it on in iOS Settings."
        case .restricted: return "Background App Refresh is restricted on this device, so no check can run."
        case .available: return nil
        @unknown default: return nil
        }
    }

    /// Tells the widget how many existing servers are opted in, so it can count unchecked ones.
    func syncWidgetExpectedCount() async {
        // After a failed load the list is empty, not the opted-in servers gone.
        guard !isDemoMode, !serversLoadFailed else { return }
        let known = Set(servers.map(\.id))
        let expected = BackgroundAlertStore.loadConfig().serverIDs.filter(known.contains).count
        await HealthWidgetCacheWriter.shared.setExpectedServerCount(expected)
    }

    var backgroundAlertsLastRunAt: Date? {
        BackgroundAlertStore.loadState().lastRunAt
    }

    /// When THIS server was last actually probed, distinct from the global cycle time, and whether that covered
    /// its rules. Nil while no cycle has reached it.
    func backgroundCheckNote(for serverID: UUID?, rules: [HealthRule]) -> String? {
        guard let serverID else { return nil }
        let state = BackgroundAlertStore.loadState()
        guard let lastChecked = state.lastCheckedAt[serverID] else { return nil }
        return BackgroundCheckNote.text(
            lastChecked: lastChecked, rulesChecked: state.rulesCheckedAt[serverID],
            hasEnabledRules: rules.contains(where: \.enabled), signIn: state.signInProblems[serverID]?.outcome,
            relative: { $0.formatted(.relative(presentation: .named)) })
    }

    /// Names the server and finding behind an opened alert, or explains that it is gone.
    func presentAlertOpen(_ route: NodexIntentRoute, findingID: String) {
        let server = route.serverID.flatMap { id in servers.first { $0.id == id } }
        let firing = route.serverID.flatMap { BackgroundAlertStore.loadState().firing[$0]?[findingID] }
        let outcome = AlertOpenOutcome.resolve(serverName: server?.displayName, firingTitle: firing?.title)
        intentRouteNotice = .init(title: outcome.title, message: outcome.message)
    }

    // MARK: - Scheduling

    /// False when a check is wanted but iOS did not accept the request.
    @discardableResult
    func scheduleBackgroundHealthCheck() -> Bool {
        guard !BackgroundAlertStore.loadConfig().serverIDs.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundHealthCheckTaskID)
            return true
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundHealthCheckTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            // Expected on simulator and in UI tests; harmless to log and move on.
            logger.info("Background health check scheduling unavailable: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Fair order

    /// When each server was last dialled. A run that ends inside its first dials completes no check, so this
    /// moves those servers back next time. A server that no run had a free slot for keeps its place and leads
    /// the next run.
    private static func loadLeadAttempts() -> [UUID: Date] {
        BackgroundAlertStore.defaults.data(forKey: leadAttemptsKey)
            .flatMap { try? JSONDecoder().decode([UUID: Date].self, from: $0) } ?? [:]
    }

    private static func recordLeadAttempt(_ serverID: UUID, configured: [UUID]) {
        var attempts = loadLeadAttempts().filter { configured.contains($0.key) }
        attempts[serverID] = Date()
        guard let data = try? JSONEncoder().encode(attempts) else { return }
        BackgroundAlertStore.defaults.set(data, forKey: leadAttemptsKey)
    }

    /// The operation's value, or nil when it fails, passes `seconds` or the caller is cancelled. It returns at
    /// that moment and leaves the cancelled operation behind: a stalled SSH connect can outlive its cancellation.
    private nonisolated static func result<T: Sendable>(
        within seconds: TimeInterval, of operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        let (results, continuation) = AsyncStream.makeStream(of: T?.self)
        let work = Task {
            let value = try? await operation()
            continuation.yield(value)
            continuation.finish()
        }
        let deadline = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            continuation.finish()
        }
        defer {
            work.cancel()
            deadline.cancel()
        }
        for await value in results { return value }
        return nil
    }

    // MARK: - One wake cycle

    func runBackgroundHealthCheck() async {
        // Re-arm first so a failure anywhere below never kills the chain.
        scheduleBackgroundHealthCheck()

        // Without the persistent store, or after a failed load, the server list is empty: every configured
        // server would look stale and be pruned, and SSHClient refuses to connect.
        guard modelContext != nil, !serversLoadFailed else {
            logger.info("Background health check skipped: saved servers unavailable")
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

        // A run with more servers than it can dial at once starts with those checked least recently, so it does
        // not always skip the same ones. Having been dialled counts too, completed or not.
        let ordered = BackgroundCheckOrder.order(
            config.serverIDs,
            lastCheckedAt: BackgroundAlertStore.loadState().lastCheckedAt
                .merging(Self.loadLeadAttempts()) { max($0, $1) })
        for serverID in ordered where !servers.contains(where: { $0.id == serverID }) {
            staleServerIDs.insert(serverID)
            await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date())
        }
        // Remove only the stale IDs from the configuration as it is now: the user may toggle a server meanwhile.
        if !staleServerIDs.isEmpty { BackgroundAlertStore.removeServers(staleServerIDs) }

        await checkServers(
            ordered.filter { !staleServerIDs.contains($0) }, configured: config.serverIDs,
            notifyRecoveries: config.notifyRecoveries, since: started)

        guard !Task.isCancelled else { return }
        BackgroundAlertStore.update { $0.lastRunAt = Date() }
        logger.info("Background health check completed")
    }

    /// Dials the servers side by side and reports each as soon as it is known, so one that stays silent delays
    /// nobody else. Those that answer go on to their rules, a few at a time.
    private func checkServers(
        _ order: [UUID], configured: [UUID], notifyRecoveries: Bool, since started: Date
    ) async {
        await withTaskGroup(of: BackgroundCheckStep.self) { group in
            var queue = BackgroundRunQueue(order: order)
            var answered: [UUID: BackgroundCheckTarget] = [:]

            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(started)
                while let serverID = queue.nextDial(elapsed: elapsed) {
                    guard BackgroundAlertStore.isEnabled(serverID: serverID), let target = checkTarget(serverID) else {
                        queue.finishedDial(serverID, needsMeasurement: false)
                        continue
                    }
                    // Saved before the dial, so a run that ends inside it has already moved this server back.
                    Self.recordLeadAttempt(serverID, configured: configured)
                    group.addTask { BackgroundCheckStep.dialled(target, await AppViewModel.dial(target.host)) }
                }
                while let serverID = queue.nextMeasurement(elapsed: elapsed) {
                    guard let target = answered.removeValue(forKey: serverID) else {
                        queue.finishedMeasurement()
                        continue
                    }
                    let standing = BackgroundAlertStore.loadState().signInProblems[serverID]?
                        .standingOutcome(for: Self.signInMarker(for: target.host))
                    let client = sshClient
                    group.addTask {
                        BackgroundCheckStep.measured(
                            target, await AppViewModel.measure(target, standingSignIn: standing, client: client))
                    }
                }
                for serverID in queue.takeUnmeasured(elapsed: elapsed) {
                    guard let target = answered.removeValue(forKey: serverID) else { continue }
                    await completeCheck(
                        target, dial: .connected, reading: BackgroundServerReading(), notifyRecoveries: notifyRecoveries)
                }

                guard let step = await group.next(), !Task.isCancelled else { break }
                switch step {
                case .dialled(let target, let probe):
                    let serverID = target.host.id
                    let hasMore = probe == .connected
                        && !(target.plan.externalHTTPProbes.isEmpty && target.plan.onHostRules.isEmpty)
                    queue.finishedDial(serverID, needsMeasurement: hasMore)
                    if hasMore {
                        answered[serverID] = target
                        continue
                    }
                    // A DNS or routing fault on the phone's side, or silence at an address that only works on
                    // another network, is not a reading of the server: its firing state, widget row and
                    // last-check time stay as they were.
                    guard probe.judgesServer(
                        host: target.host.hostname,
                        alertsWhenPrivateHostIsSilent: BackgroundAlertStore.alertsWhenPrivateHostIsSilent(serverID: serverID))
                    else {
                        logger.info("Background health check: server not checked, not reachable from this network")
                        // It held a slot for a whole dial, so it goes to the back as if it had been checked.
                        Self.recordLeadAttempt(serverID, configured: configured)
                        continue
                    }
                    await completeCheck(
                        target, dial: probe, reading: BackgroundServerReading(), notifyRecoveries: notifyRecoveries)
                case .measured(let target, let reading):
                    queue.finishedMeasurement()
                    await completeCheck(target, dial: .connected, reading: reading, notifyRecoveries: notifyRecoveries)
                }
            }
            group.cancelAll()
        }
    }

    private func checkTarget(_ serverID: UUID) -> BackgroundCheckTarget? {
        guard let host = servers.first(where: { $0.id == serverID }) else { return nil }
        let rules = HealthRuleStorage.load(for: serverID).filter(\.enabled)
        return BackgroundCheckTarget(
            host: host, rules: rules, plan: BackgroundProbePlanner.plan(for: rules), startedAt: Date())
    }

    /// One retry guards against a transient blip becoming a page. A fault on the phone's side is not retried:
    /// that dial already waited its whole window for the network.
    private nonisolated static func dial(_ host: HostConfig) async -> BackgroundDialOutcome {
        let first = await ExternalProbe.sshProbe(host: host.hostname, port: host.port, timeout: reachabilityTimeout)
        guard first != .connected, first.judgesServer, !Task.isCancelled else { return first }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled else { return .cancelled }
        return await ExternalProbe.sshProbe(host: host.hostname, port: host.port, timeout: reachabilityTimeout)
    }

    /// The rules of a server that answered: public URLs from the phone, the rest on the host. On a locked device
    /// the Keychain read inside SSH auth fails and this falls through to phone-side facts only. Never prompt,
    /// never weaken the credential tier. A host that greets but stalls in SSH ends here at the deadline the
    /// same way. `standingSignIn` is a refusal that still stands: the server is not asked again.
    private nonisolated static func measure(
        _ target: BackgroundCheckTarget, standingSignIn: BackgroundSignInOutcome?, client: HostKeyGatedSSHClient
    ) async -> BackgroundServerReading {
        async let httpResults = probeExternalHTTP(target.plan.externalHTTPProbes)
        var reading = BackgroundServerReading()
        if !target.plan.onHostRules.isEmpty {
            if let standingSignIn {
                reading.signIn = standingSignIn
            } else {
                let limit = onHostFactsTimeout
                let gathered = await result(within: limit, of: {
                    await client.backgroundReading(
                        of: target.host, rules: target.plan.onHostRules, commandTimeout: limit)
                })
                if let gathered { reading = gathered }
            }
        }
        reading.httpResults = await httpResults
        return reading
    }

    /// Evaluates, publishes and delivers one finished check.
    private func completeCheck(
        _ target: BackgroundCheckTarget, dial: BackgroundDialOutcome, reading: BackgroundServerReading,
        notifyRecoveries: Bool
    ) async {
        guard !Task.isCancelled, isStillChecked(target.host) else { return }
        let host = target.host
        let serverID = host.id
        applySignIn(reading, to: host)

        let outcome = BackgroundProbeOutcome(sshReachable: dial == .connected, httpResults: reading.httpResults)
        var evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: host.displayName,
            rules: target.rules,
            plan: target.plan,
            outcome: outcome,
            onHostFacts: reading.onHostFacts,
            onHostCoverage: reading.onHostCoverage,
            firing: AlertReNotificationPolicy.firingSeverities(
                BackgroundAlertStore.loadState().firing[serverID] ?? [:])
        )
        // Say how the dial failed. Only the message changes: the finding's ID and
        // title identify the firing alert across cycles.
        if let message = dial.failureMessage(serverName: host.displayName) {
            for index in evaluation.findings.indices
            where evaluation.findings[index].ruleID == BackgroundReachabilityRule.ruleID {
                evaluation.findings[index].message = message
            }
        }
        if let refused = BackgroundSignInRule.finding(
            for: reading.signIn, serverDisplayName: host.displayName, host: host.hostname) {
            evaluation.findings.append(refused)
        }
        // Read the persisted state now, after the awaits, so a Snooze tapped
        // during the probes is seen by this decision.
        let (stamp, seenState) = BackgroundAlertStore.beginEvaluation()
        let seenOverrides = seenState.overrides[serverID] ?? [:]
        let decision = AlertDeliveryPolicy.decide(
            findings: evaluation.findings,
            previouslyFiring: seenState.firing[serverID] ?? [:],
            overrides: seenOverrides,
            skippedRuleIDs: evaluation.skippedRuleIDs.union(reading.signIn.unjudgedRuleIDs),
            recentlyRecovered: seenState.recentlyRecovered[serverID] ?? [:],
            now: target.startedAt
        )

        // Publish this completed check to the widget cache before delivery can suspend. A
        // cancelled, unreached or budget-skipped server never gets here, so its old row keeps
        // its old time.
        await HealthWidgetCacheWriter.shared.upsert(
            row: HealthWidgetRow.make(
                serverID: serverID, checkedAt: target.startedAt, outcome: outcome,
                findings: evaluation.findings, skippedRuleIDs: evaluation.skippedRuleIDs,
                firing: decision.newFiring, hasEnabledRules: !target.rules.isEmpty, signIn: reading.signIn))
        guard !Task.isCancelled, isStillChecked(host) else { return }

        // Per finding: post (or clear), then persist that finding's firing
        // change; the state is re-read before each post (see deliver).
        await BackgroundAlertStore.deliver(
            serverID: serverID, decision: decision, seenOverrides: seenOverrides,
            notifyRecoveries: notifyRecoveries,
            allRulesChecked: !target.rules.isEmpty && evaluation.skippedRuleIDs.isEmpty,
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
    }

    /// False when the server was opted out, deleted or re-pointed (host, port, user or credential) while it was
    /// probing: a result for settings the user no longer has must become neither a widget row nor an alert.
    private func isStillChecked(_ host: HostConfig) -> Bool {
        guard BackgroundAlertStore.isEnabled(serverID: host.id),
            let current = servers.first(where: { $0.id == host.id })
        else { return false }
        return current.hostname == host.hostname && current.port == host.port && current.username == host.username
            && current.authMethod == host.authMethod
    }

    /// Records how the sign-in went. A refusal holds the server for every automatic caller, as it does when the
    /// app itself meets one (D40), and is kept for the next launch, so the credential is offered once.
    private func applySignIn(_ reading: BackgroundServerReading, to host: HostConfig) {
        let pauses = reading.signIn == .credentialRejected
            || (reading.signIn == .hostKeyChanged && BackgroundSignInRule.pausesAfterHostKeyChange(host: host.hostname))
        BackgroundAlertStore.recordSignIn(
            reading.signIn, pausedFor: pauses ? Self.signInMarker(for: host) : nil, serverID: host.id)
        guard pauses, let failure = reading.signInFailure else { return }
        if host.id == selectedServerID {
            stopForHostKeyFailure(failure, serverID: host.id)
        } else {
            sshClient.hold(host.id, after: failure)
        }
    }

    /// Identifies an address and credential without storing either: a new password or key gets a new Keychain ID.
    private static func signInMarker(for host: HostConfig) -> String {
        let method: String
        switch host.authMethod {
        case .password(let id): method = "password \(id)"
        case .keyFile(let path): method = "file \(path)"
        case .keyData(let id): method = "key \(id)"
        case .none: method = "none"
        }
        let text = [host.hostname, String(host.port), host.username, method].joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func probeExternalHTTP(_ probes: [ExternalHTTPProbe]) async -> [String: Bool] {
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
        // The state can say connected before the server has answered (the first connect after setup assumes it), so a probe
        // that failed proves nothing: not even a stored "unreachable" alert may recover from it.
        guard !outcome.unevaluated.contains(where: { $0.reason == .probeFailed || $0.reason == .notConnected })
        else { return }
        backgroundSignInWorked(for: serverID)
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

private extension HostKeyGatedSSHClient {
    /// Signs in on a connection of its own, which closes afterwards, so no login session stays open while iOS
    /// suspends the app and none that the user opened is touched. Nothing is shown to the user, and the one
    /// command runs with the user's own rights.
    func backgroundReading(
        of host: HostConfig, rules: [HealthRule], commandTimeout: TimeInterval
    ) async -> BackgroundServerReading {
        do {
            guard let plan = try BackgroundHostFactsPolicy.plan(
                for: rules, containerRuntime: host.ownContainerRuntime), plan.privilege == .user
            else {
                return BackgroundServerReading()
            }
            let command = try BackgroundHostFactsPolicy.execCommand(for: plan)
            let raw = try await HostKeyTrustMode.$mayPrompt.withValue(false) {
                try await gated(host) {
                    try await base.executeOnPrivateConnection(
                        on: host, rawCommand: command, timeout: min(plan.timeout, commandTimeout), maxRetries: 0)
                }
            }
            let gathered = BackgroundHostFactsPolicy.parse(raw)
            return BackgroundServerReading(
                onHostFacts: gathered.facts, onHostCoverage: gathered.coverage, signIn: .accepted)
        } catch let refusal as HostKeyHoldRefusal {
            return BackgroundServerReading(signIn: Self.signInOutcome(for: refusal.hostKeyError))
        } catch let error as SSHError {
            return BackgroundServerReading(signIn: Self.signInOutcome(for: error), signInFailure: error)
        } catch {
            return BackgroundServerReading()
        }
    }

    static func signInOutcome(for error: SSHError) -> BackgroundSignInOutcome {
        switch error {
        case .authenticationFailed: return .credentialRejected
        case .hostKeyMismatch: return .hostKeyChanged
        case .hostKeyNotTrusted: return .hostKeyNotTrusted
        default: return .notKnown
        }
    }
}
