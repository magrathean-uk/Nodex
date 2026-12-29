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
struct BackgroundServerReading: Sendable {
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
    private static let turnsKey = "com.nodex.backgroundAlerts.turns"

    // MARK: - Configuration

    enum BackgroundAlertsToggleResult: Equatable {
        case applied
        /// Saved, but iOS did not accept the background request, so no check is scheduled yet.
        case notScheduled
        case authorizationDenied
        case unsupportedServer
        /// Turned off again, or the server deleted, before iOS answered. Nothing was saved.
        case superseded
    }

    func isBackgroundAlertsEnabled(for serverID: UUID?) -> Bool {
        guard let serverID else { return false }
        return BackgroundAlertStore.isEnabled(serverID: serverID)
    }

    /// Enables or disables background alerts for one server. The result
    /// distinguishes a notification-permission denial from an unsupported
    /// server (demo / no selection) so the UI can explain the right reason
    /// instead of blaming permissions for everything.
    ///
    /// iOS can answer the permission question late. By then a later "off" or a deletion counts, not this request.
    @discardableResult
    func setBackgroundAlerts(
        enabled: Bool, for serverID: UUID?, subject: HealthRuleSwitch? = nil
    ) async -> BackgroundAlertsToggleResult {
        guard let serverID, serverID != Self.demoServerConfig.id else { return .unsupportedServer }
        if enabled {
            let request = BackgroundAlertStore.beginChoice(serverID: serverID, subject: subject)
            defer { BackgroundAlertStore.endChoice(request) }
            let isAllowed = await NotificationService.shared.requestAuthorization()
            guard BackgroundAlertStore.choiceStands(request) else { return .superseded }
            guard isAllowed else { return .authorizationDenied }
        }
        BackgroundAlertStore.setEnabled(enabled, serverID: serverID)
        if !enabled { await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date()) }
        await syncWidgetExpectedCount()
        let scheduled = scheduleBackgroundHealthCheck()
        return enabled && !scheduled ? .notScheduled : .applied
    }

    /// Adds or removes the rule of one service or container, and turns on the server's alerts for it when they are
    /// off. The rule is saved only while the request still stands.
    func setAlertRule(
        _ subject: HealthRuleSwitch, on: Bool, for serverID: UUID
    ) async -> BackgroundAlertsToggleResult {
        var result = BackgroundAlertsToggleResult.applied
        if !on {
            BackgroundAlertStore.withdrawChoices(for: subject, serverID: serverID)
        } else if !isBackgroundAlertsEnabled(for: serverID) {
            let request = BackgroundAlertStore.beginChoice(serverID: serverID, subject: subject)
            defer { BackgroundAlertStore.endChoice(request) }
            result = await setBackgroundAlerts(enabled: true, for: serverID, subject: subject)
            guard BackgroundAlertStore.choiceStands(request) else { return .superseded }
            guard isBackgroundAlertsEnabled(for: serverID) else { return result }
        }
        HealthRuleStorage.save(subject.setting(on, in: HealthRuleStorage.load(for: serverID)), for: serverID)
        return result
    }

    /// After a server was deleted: its alerts, their state and its widget row go with it.
    func forgetBackgroundAlerts(for serverID: UUID) {
        BackgroundAlertStore.removeServers([serverID])
        fleetCheck.forget(serverID)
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

    /// The user saved another address or credential for the server: automatic checks may sign in again, and what
    /// they learned with the old one no longer counts.
    func forgetRefusedSignIn(of serverID: UUID, addressChanged: Bool) {
        BackgroundAlertStore.signInChanged(serverID: serverID, addressChanged: addressChanged)
        fleetCheck.forget(serverID)
    }

    /// The user saved another address or account for the server: the alerts of the earlier one end without a note.
    func forgetAlertsOfEarlierEndpoint(_ serverID: UUID) {
        let findingIDs = BackgroundAlertStore.endpointChanged(serverID: serverID)
        guard !findingIDs.isEmpty else { return }
        NotificationService.shared.clearDelivered(serverID: serverID, findingIDs: findingIDs)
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
        // A row can be older than the rules: an app update can add one to those that were saved.
        let state = BackgroundAlertStore.loadState()
        await HealthWidgetCacheWriter.shared.markPartial(
            checkedBy: state.lastCheckedAt.filter { state.rulesCheckedAt[$0.key] == nil })
    }

    /// When THIS server was last actually probed, distinct from the global cycle time, and whether that covered
    /// its rules. Nil while no cycle has reached it.
    func backgroundCheckNote(for serverID: UUID?, rules: [HealthRule]) -> String? {
        guard let serverID else { return nil }
        let state = BackgroundAlertStore.loadState()
        guard let lastChecked = state.lastCheckedAt[serverID] else { return nil }
        guard !ClockPolicy.isAhead(lastChecked, of: .now) else {
            return "The clock of this device was wrong during the last check."
        }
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

    /// When each server last had its turn in a run (`BackgroundRunQueue.turns`). The time of its last check is no
    /// substitute: that also moves when a server answered too late for its rules.
    private static func loadTurns() -> [UUID: Date] {
        BackgroundAlertStore.defaults.data(forKey: turnsKey)
            .flatMap { try? JSONDecoder().decode([UUID: Date].self, from: $0) } ?? [:]
    }

    private static func saveTurns(_ turns: [UUID: Date]) {
        guard let data = try? JSONEncoder().encode(turns) else { return }
        BackgroundAlertStore.defaults.set(data, forKey: turnsKey)
    }

    /// The operation's value, or nil when it fails, passes `seconds` or the caller is cancelled. It returns at
    /// that moment and leaves the cancelled operation behind: a stalled SSH connect can outlive its cancellation.
    nonisolated static func result<T: Sendable>(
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

        for serverID in config.serverIDs where !servers.contains(where: { $0.id == serverID }) {
            staleServerIDs.insert(serverID)
            await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID], at: Date())
        }
        // Remove only the stale IDs from the configuration as it is now: the user may toggle a server meanwhile.
        if !staleServerIDs.isEmpty { BackgroundAlertStore.removeServers(staleServerIDs) }

        await checkServers(
            config.serverIDs.filter { !staleServerIDs.contains($0) }, notifyRecoveries: config.notifyRecoveries,
            since: started)

        guard !Task.isCancelled else { return }
        logger.info("Background health check completed")
    }

    /// Dials the servers side by side and reports each as soon as it is known, so one that stays silent delays
    /// nobody else. Those that answer go on to their rules, a few at a time. A run with more servers than it has
    /// time for starts with those whose last turn is longest ago, so it does not always skip the same ones.
    private func checkServers(_ serverIDs: [UUID], notifyRecoveries: Bool, since started: Date) async {
        await withTaskGroup(of: BackgroundCheckStep.self) { group in
            var queue = BackgroundRunQueue(servers: serverIDs, turns: Self.loadTurns(), started: started)
            var answered: [UUID: BackgroundCheckTarget] = [:]

            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(started)
                while let serverID = queue.nextDial(elapsed: elapsed) {
                    guard BackgroundAlertStore.isEnabled(serverID: serverID), let target = checkTarget(serverID) else {
                        queue.finishedDial(serverID, needsMeasurement: false, elapsed: elapsed)
                        continue
                    }
                    // Saved before the dial, so a run that ends inside it has already moved this server back.
                    Self.saveTurns(queue.turns)
                    group.addTask { BackgroundCheckStep.dialled(target, await AppViewModel.dial(target.host)) }
                }
                while let serverID = queue.nextMeasurement(elapsed: elapsed) {
                    Self.saveTurns(queue.turns)
                    // The server waited for a slot. What the user changed meanwhile needs no sign-in any more.
                    guard let target = answered.removeValue(forKey: serverID), isStillChecked(target.host),
                        hasCurrentRules(target)
                    else {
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

                guard let step = await group.next() else { break }
                guard !Task.isCancelled else {
                    keepSignIn(of: step)
                    break
                }
                switch step {
                case .dialled(let target, let probe):
                    let serverID = target.host.id
                    let hasMore = probe == .connected
                        && !(target.plan.externalHTTPProbes.isEmpty && target.plan.onHostRules.isEmpty)
                    queue.finishedDial(
                        serverID, needsMeasurement: hasMore, elapsed: Date().timeIntervalSince(started))
                    Self.saveTurns(queue.turns)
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
            for await step in group { keepSignIn(of: step) }
        }
    }

    /// iOS ended the run during this step, so nothing is evaluated any more. How the sign-in went is kept all the
    /// same: the next run must not offer a refused credential again.
    private func keepSignIn(of step: BackgroundCheckStep) {
        guard case .measured(let target, let reading) = step else { return }
        keepSignIn(of: reading, on: target.host)
    }

    private func keepSignIn(of reading: BackgroundServerReading, on host: HostConfig) {
        guard isUnchanged(host) else { return }
        _ = applySignIn(reading, to: host)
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

    /// The rules of a server that answered: public URLs from the phone, the rest on the host. `standingSignIn` is a
    /// refusal that still stands: the server is not asked again.
    private nonisolated static func measure(
        _ target: BackgroundCheckTarget, standingSignIn: BackgroundSignInOutcome?, client: HostKeyGatedSSHClient
    ) async -> BackgroundServerReading {
        async let httpResults = probeExternalHTTP(target.plan.externalHTTPProbes)
        var reading = BackgroundServerReading()
        if !target.plan.onHostRules.isEmpty {
            if let standingSignIn {
                reading.signIn = standingSignIn
            } else {
                reading = await signInAndRead(
                    target.host, rules: target.plan.onHostRules, limit: onHostFactsTimeout, client: client)
            }
        }
        reading.httpResults = await httpResults
        return reading
    }

    /// One sign-in without the user, and the facts that `rules` need from the host, within `limit` seconds. On a
    /// locked device the Keychain read inside SSH auth fails and nothing is learned. Never prompt, never weaken the
    /// credential tier. A host that greets but stalls in SSH ends here at the deadline the same way, unless the
    /// credential went out by then.
    nonisolated static func signInAndRead(
        _ host: HostConfig, rules: [HealthRule], limit: TimeInterval, client: HostKeyGatedSSHClient
    ) async -> BackgroundServerReading {
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let gathered = await result(within: limit, of: {
            await client.backgroundReading(of: host, rules: rules, commandTimeout: limit, tracker: tracker)
        })
        // A check that was cut short proves less than a server that had its whole time.
        return gathered ?? BackgroundServerReading(
            signIn: tracker?.outcome(ranOutOfTime: !Task.isCancelled) ?? .notKnown,
            signInFailure: .authenticationFailed(
                SSHAuthenticationCoordinator.failureMessage(for: tracker, reason: .noAnswer)))
    }

    /// Evaluates, publishes and delivers one finished check.
    private func completeCheck(
        _ target: BackgroundCheckTarget, dial: BackgroundDialOutcome, reading: BackgroundServerReading,
        notifyRecoveries: Bool
    ) async {
        guard !Task.isCancelled, isStillChecked(target.host) else {
            keepSignIn(of: reading, on: target.host)
            return
        }
        let host = target.host
        let serverID = host.id
        let signIn = applySignIn(reading, to: host)
        guard hasCurrentRules(target) else { return }

        let outcome = BackgroundProbeOutcome(sshReachable: dial.isReachable, httpResults: reading.httpResults)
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
        evaluation.skippedRuleIDs.formUnion(dial.unjudgedRuleIDs)
        // Say how the dial failed. Only the message changes: the finding's ID and
        // title identify the firing alert across cycles.
        if let message = dial.failureMessage(serverName: host.displayName) {
            for index in evaluation.findings.indices
            where evaluation.findings[index].ruleID == BackgroundReachabilityRule.ruleID {
                evaluation.findings[index].message = message
            }
        }
        if let refused = BackgroundSignInRule.finding(
            for: signIn, serverDisplayName: host.displayName, host: host.hostname) {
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
            skippedRuleIDs: evaluation.skippedRuleIDs.union(signIn.unjudgedRuleIDs),
            configuredRuleIDs: AlertDeliveryPolicy.ruleIDsInForce(target.rules),
            recentlyRecovered: seenState.recentlyRecovered[serverID] ?? [:],
            unannounced: seenState.unannounced[serverID] ?? [:],
            now: target.startedAt
        )

        // Publish this completed check to the widget cache before delivery can suspend. A
        // cancelled, unreached or budget-skipped server never gets here, so its old row keeps
        // its old time.
        await HealthWidgetCacheWriter.shared.upsert(
            row: HealthWidgetRow.make(
                serverID: serverID, checkedAt: target.startedAt, outcome: outcome,
                findings: evaluation.findings, skippedRuleIDs: evaluation.skippedRuleIDs,
                firing: decision.newFiring.merging(decision.newUnannounced) { $1 },
                hasEnabledRules: !target.rules.isEmpty, signIn: signIn))
        guard !Task.isCancelled, isStillChecked(host), hasCurrentRules(target) else { return }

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
        BackgroundAlertStore.isEnabled(serverID: host.id) && isUnchanged(host)
    }

    /// Whether the server is still saved with the address and credential that a check used.
    func isUnchanged(_ host: HostConfig) -> Bool {
        guard let current = servers.first(where: { $0.id == host.id }) else { return false }
        return current.hostname == host.hostname && current.port == host.port
            && current.username.utf8.elementsEqual(host.username.utf8)
            && current.authMethod == host.authMethod
    }

    /// False when the user changed the rules while the server was probing: the old ones judge nothing any more, and
    /// the next check reads the present ones.
    private func hasCurrentRules(_ target: BackgroundCheckTarget) -> Bool {
        HealthRuleStorage.load(for: target.host.id).filter(\.enabled) == target.rules
    }

    /// Records how a sign-in went that this check tried, and returns what the check can say about it. A refusal
    /// that pauses holds the server for every automatic caller, as it does when the app itself meets one (D40),
    /// and is kept for the next launch, so the credential is offered once. A refusal that was known before, from
    /// an earlier check or from the app's own hold, is reported but recorded nowhere: nobody was asked.
    func applySignIn(_ reading: BackgroundServerReading, to host: HostConfig) -> BackgroundSignInOutcome {
        guard reading.signIn == .accepted || reading.signInFailure != nil else { return reading.signIn }
        // With the app open on this server the user's own connection decides, which waits longer for an answer.
        if [.signInNotAnswered, .signInCutOff].contains(reading.signIn), host.id == selectedServerID,
            UIApplication.shared.applicationState == .active { return .notKnown }
        let problem = BackgroundAlertStore.recordSignIn(
            reading.signIn, marker: Self.signInMarker(for: host), host: host.hostname, serverID: host.id)
        if let failure = reading.signInFailure, problem?.pausedFor != nil {
            if host.id == selectedServerID {
                stopForHostKeyFailure(failure, serverID: host.id)
            } else {
                sshClient.hold(host.id, after: failure)
            }
        }
        return problem?.outcome ?? reading.signIn
    }

    /// Identifies an address and credential without storing either: a new password or key gets a new Keychain ID.
    static func signInMarker(for host: HostConfig) -> String {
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
        // One catch-up at a time: a return to the app replaces the one that an earlier return started.
        alertCatchUpTask?.cancel()
        alertCatchUpTask = nil
        guard !isDemoMode, BackgroundAlertStore.isEnabled(serverID: serverID) else { return }
        alertCatchUpTask = Task { [weak self] in
            for _ in 0..<30 {
                guard let self, self.isSceneActive, !Task.isCancelled else { return }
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
        let host = hostConfig
        let rules = HealthRuleStorage.load(for: serverID).filter(\.enabled)
        guard !rules.isEmpty else { return }

        guard let outcome = await evaluateHealthRulesOutcome(rules) else { return }
        guard !Task.isCancelled, connectionState == .connected, hostConfig.id == serverID else { return }
        // Alerts switched off, another address or changed rules: the reading was made for settings that are gone.
        guard isStillChecked(host), HealthRuleStorage.load(for: serverID).filter(\.enabled) == rules else { return }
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
        of host: HostConfig, rules: [HealthRule], commandTimeout: TimeInterval, tracker: AuthAttemptTracker?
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
                        on: host, rawCommand: command, timeout: min(plan.timeout, commandTimeout), maxRetries: 0,
                        authTracker: tracker)
                }
            }
            let gathered = BackgroundHostFactsPolicy.parse(raw)
            return BackgroundServerReading(
                onHostFacts: gathered.facts, onHostCoverage: gathered.coverage, signIn: .accepted)
        } catch let refusal as HostKeyHoldRefusal {
            // The app holds the server itself. Without a failure of its own the check records nothing.
            return BackgroundServerReading(signIn: refusal.signInOutcome)
        } catch let error as SSHError {
            return BackgroundServerReading(
                signIn: Self.signInOutcome(for: error, tracker: tracker), signInFailure: error)
        } catch {
            return BackgroundServerReading()
        }
    }

    /// Read from the tracker, because the error calls every sign-in rejected whose connection ended.
    static func signInOutcome(for error: SSHError, tracker: AuthAttemptTracker?) -> BackgroundSignInOutcome {
        switch error {
        case .hostKeyMismatch: return .hostKeyChanged
        case .hostKeyNotTrusted: return .hostKeyNotTrusted
        default: return tracker?.outcome(ranOutOfTime: false) ?? .notKnown
        }
    }
}

extension HostKeyHoldRefusal {
    /// How the sign-in went that made the app hold the server.
    var signInOutcome: BackgroundSignInOutcome {
        switch hostKeyError {
        case .hostKeyMismatch: return .hostKeyChanged
        case .hostKeyNotTrusted: return .hostKeyNotTrusted
        case .authenticationFailed(let message):
            // The message is all that tells the two apart, and it is a fixed text of the app.
            let noAnswer = SSHAuthenticationCoordinator.failureMessage(for: nil, reason: .noAnswer)
            return message == noAnswer ? .signInNotAnswered : .credentialRejected
        default: return .notKnown
        }
    }
}

private extension AuthAttemptTracker {
    func outcome(ranOutOfTime: Bool) -> BackgroundSignInOutcome {
        let wasLate = failureReason == .noAnswer
        return .ofCredential(
            offered: credentialOffered, accepted: credentialAccepted, refused: failureReason != nil && !wasLate,
            ranOutOfTime: ranOutOfTime || wasLate)
    }
}
