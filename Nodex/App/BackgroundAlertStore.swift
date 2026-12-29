//
//  BackgroundAlertStore.swift
//  Nodex
//
//  Persistence for background alerting configuration and the cross-cycle state
//  `AlertDeliveryPolicy` needs (firing findings, snooze and acknowledge
//  overrides). It lives in standard UserDefaults (`NodexSystemSurfaceStorage`),
//  not in the App Group, which holds only the widget file. Stores no
//  credentials and no command output — only server IDs, rule identities,
//  titles, and severities.
//

import Foundation
import NodexCore

enum BackgroundAlertStore {
    static let configKey = "com.nodex.backgroundAlerts.config"
    static let stateKey = "com.nodex.backgroundAlerts.state"

    struct Config: Codable, Equatable {
        var serverIDs: [UUID] = []
        var notifyRecoveries: Bool = true
        /// Servers at a private address whose silence should alert all the same. Optional, because
        /// configurations saved before it existed have to decode.
        var alertWhenPrivateHostIsSilent: [UUID]?
    }

    /// Standard defaults in production; tests inject their own suite so
    /// parallel harness programs cannot share one defaults domain.
    nonisolated(unsafe) static var defaults: UserDefaults = NodexSystemSurfaceStorage.defaults

    // MARK: - Config

    static func loadConfig() -> Config {
        decode(Config.self, forKey: configKey) ?? Config()
    }

    private static func saveConfig(_ config: Config) {
        encode(config, forKey: configKey)
    }

    /// Read-modify-write of the configuration under the state lock, so a caller
    /// changes only what it means to (never saves a copy loaded earlier).
    static func updateConfig(_ body: (inout Config) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        var config = loadConfig()
        body(&config)
        saveConfig(config)
    }

    /// Drops servers that no longer exist, with all that was kept for them; every other setting is left as
    /// saved now.
    static func removeServers(_ ids: Set<UUID>) {
        updateConfig {
            $0.serverIDs.removeAll(where: ids.contains)
            $0.alertWhenPrivateHostIsSilent?.removeAll(where: ids.contains)
        }
        ids.forEach { id in changeChoices { $0.withdraw(serverID: id) } }
        update { state in ids.forEach { state.forget($0) } }
    }

    static func isEnabled(serverID: UUID) -> Bool {
        loadConfig().serverIDs.contains(serverID)
    }

    /// The Background Checks list. The configuration is read once for the whole list and kept only for this call,
    /// so the next list sees a toggle or a deleted server. Checks and deliveries ask `isEnabled` afresh instead.
    static func reports(
        of servers: [(id: UUID, name: String)], state: BackgroundAlertState, rows: [HealthWidgetRow],
        enabled: Set<UUID>? = nil, now: Date
    ) -> [BackgroundCheckReport] {
        let enabled = enabled ?? Set(loadConfig().serverIDs)
        let rowByServer = Dictionary(rows.map { ($0.serverID, $0) }, uniquingKeysWith: { first, _ in first })
        return BackgroundCheckReport.ordered(
            servers.map { server in
                BackgroundCheckReport.make(
                    serverID: server.id, serverName: server.name, isEnabled: enabled.contains(server.id), state: state,
                    row: rowByServer[server.id], now: now)
            })
    }

    static func setEnabled(_ enabled: Bool, serverID: UUID) {
        updateConfig { config in
            var ids = Set(config.serverIDs)
            if enabled {
                ids.insert(serverID)
            } else {
                ids.remove(serverID)
            }
            config.serverIDs = ids.sorted { $0.uuidString < $1.uuidString }
        }

        // Alerts that come back on start afresh: an old check time says nothing by then. A refused sign-in still
        // stands, because the Fleet Board must not offer the credential again either.
        if !enabled {
            changeChoices { $0.withdraw(serverID: serverID) }
            update { $0.forgetAlerts(of: serverID) }
        }
    }

    // MARK: - Choices that wait for the notification permission

    /// For the whole process, so that a switch in another window counts as well. Never saved: a request does not
    /// outlive the app.
    private nonisolated(unsafe) static var choices = AlertChoices()

    @discardableResult
    private static func changeChoices<Value>(_ body: (inout AlertChoices) -> Value) -> Value {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body(&choices)
    }

    /// Call before asking for the permission, and `endChoice` when the request is done.
    static func beginChoice(serverID: UUID, subject: HealthRuleSwitch? = nil) -> AlertChoices.Request {
        changeChoices { $0.begin(serverID: serverID, subject: subject) }
    }

    /// False once the user turned off what `request` asks for, or its server is gone. Nothing may be saved for it then.
    static func choiceStands(_ request: AlertChoices.Request) -> Bool {
        changeChoices { $0.stands(request) }
    }

    static func endChoice(_ request: AlertChoices.Request) {
        changeChoices { $0.end(request) }
    }

    static func withdrawChoices(for subject: HealthRuleSwitch, serverID: UUID) {
        changeChoices { $0.withdraw(subject, serverID: serverID) }
    }

    /// For Reset App, which deletes the saved configuration as a whole.
    static func withdrawAllChoices() {
        changeChoices { $0.withdrawAll() }
    }

    /// Whether a server at a private address counts as unreachable when it does not answer. Off unless the
    /// user turned it on: away from its network or VPN it never answers.
    static func alertsWhenPrivateHostIsSilent(serverID: UUID) -> Bool {
        loadConfig().alertWhenPrivateHostIsSilent?.contains(serverID) == true
    }

    static func setAlertsWhenPrivateHostIsSilent(_ enabled: Bool, serverID: UUID) {
        updateConfig { config in
            var ids = (config.alertWhenPrivateHostIsSilent ?? []).filter { $0 != serverID }
            if enabled { ids.append(serverID) }
            config.alertWhenPrivateHostIsSilent = ids.isEmpty ? nil : ids
        }
    }

    // MARK: - State

    static func loadState() -> BackgroundAlertState {
        decode(BackgroundAlertState.self, forKey: stateKey) ?? BackgroundAlertState()
    }

    private static func saveState(_ state: BackgroundAlertState) {
        encode(state, forKey: stateKey)
    }

    private static let stateLock = NSLock()

    /// Evaluation order, in this process (the background task and the foreground
    /// reconciliation both run here). Each evaluation takes a stamp when it reads
    /// the state; `evaluationStamps` holds, per server and finding, the stamp of the
    /// evaluation that last changed that firing entry. A write carrying an older stamp
    /// is skipped, so a check that was suspended in a post cannot undo what a newer
    /// evaluation recorded.
    private nonisolated(unsafe) static var evaluationCounter: UInt64 = 0
    private nonisolated(unsafe) static var evaluationStamps: [UUID: [String: UInt64]] = [:]
    /// Per server, the stamp of its last change of address or account: no earlier evaluation says anything about it.
    private nonisolated(unsafe) static var endpointStamps: [UUID: UInt64] = [:]

    /// Call with the state lock held.
    private static func bumpStamp() -> UInt64 {
        evaluationCounter += 1
        return evaluationCounter
    }

    /// Whether a newer evaluation changed `findingID`'s firing entry, or any entry of the
    /// server when no finding is given (a write that replaces them all).
    private static func isStale(_ stamp: UInt64?, serverID: UUID, findingID: String? = nil) -> Bool {
        guard let stamp else { return false }
        if (endpointStamps[serverID] ?? 0) > stamp { return true }
        guard let stamps = evaluationStamps[serverID] else { return false }
        let latest = findingID == nil ? stamps.values.max() : findingID.flatMap { stamps[$0] }
        return (latest ?? 0) > stamp
    }

    /// Whether no newer evaluation or rule change has touched `findingID` since `stamp`.
    private static func isCurrent(_ stamp: UInt64, serverID: UUID, findingID: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !isStale(stamp, serverID: serverID, findingID: findingID)
    }

    /// Starts an evaluation: its stamp and the state it decides from, atomically.
    static func beginEvaluation() -> (stamp: UInt64, state: BackgroundAlertState) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (bumpStamp(), loadState())
    }

    /// The only way to change state: reads the persisted state at the time of
    /// the write, applies `body`, saves, all under one lock. A caller never
    /// saves a whole state it loaded earlier, so a snooze tapped while a
    /// background check was running is not overwritten by that check's save.
    /// Nothing is saved when `body` changed nothing.
    static func update(_ body: (inout BackgroundAlertState) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        let before = loadState()
        var state = before
        body(&state)
        if state != before { saveState(state) }
    }

    /// Applies one server's evaluation: the fields the check owns (firing,
    /// last evaluation) plus the expiry the decision made of the overrides it
    /// saw. An override the user changed since (`seenOverrides`) is left as
    /// persisted, so a Snooze or Acknowledge tapped mid-check survives.
    ///
    /// Nothing is written for a server whose alerts are off at write time, so a
    /// check that was mid-probe when the user switched them off cannot bring its
    /// firing state back; nor for an evaluation older than the one that last wrote
    /// the server's firing state. With `postsPending`, entries for notifications not yet
    /// submitted (new or escalated findings, recoveries) and the overrides of the
    /// rules about to notify stay as persisted; `markPosted` and
    /// `markRecovered` settle them one by one after each submission. Until then a
    /// finding about to notify is kept as unannounced.
    /// `allRulesChecked` says that this check read every enabled rule, not only the connection.
    static func applyEvaluation(
        serverID: UUID,
        decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState],
        checkedAt: Date?,
        allRulesChecked: Bool = false,
        postsPending: Bool = false,
        stamp: UInt64? = nil
    ) {
        update { state in
            guard loadConfig().serverIDs.contains(serverID) else { return }
            let mine = stamp ?? bumpStamp()
            guard !isStale(mine, serverID: serverID) else { return }
            let firingBefore = state.firing[serverID] ?? [:]
            var firing = decision.newFiring
            var heldRules: Set<UUID> = []
            if postsPending {
                for id in decision.notify.map(\.id) + Array(decision.recovered.keys) {
                    firing[id] = state.firing[serverID]?[id]
                }
                heldRules = Set(decision.notify.map(\.ruleID))
            }
            state.firing[serverID] = firing.isEmpty ? nil : firing
            state.recentlyRecovered[serverID] =
                decision.newRecentlyRecovered.isEmpty ? nil : decision.newRecentlyRecovered
            state.unannounced[serverID] = decision.newUnannounced.isEmpty ? nil : decision.newUnannounced
            // Only an evaluation that changed a finding's firing entry outdates that
            // finding's pending post or recovery; a no-op evaluation (a foreground check
            // that still sees the same fault while the background one saw it recover)
            // or a change to another finding must not block their completion writes (D85).
            for id in Set(firingBefore.keys).union(firing.keys) where firingBefore[id] != firing[id] {
                evaluationStamps[serverID, default: [:]][id] = mine
            }
            var overrides = state.overrides[serverID] ?? [:]
            for (ruleID, seen) in seenOverrides where overrides[ruleID] == seen && !heldRules.contains(ruleID) {
                overrides[ruleID] = decision.newOverrides[ruleID]
            }
            state.overrides[serverID] = overrides.isEmpty ? nil : overrides
            if let checkedAt {
                state.lastCheckedAt[serverID] = checkedAt
                if allRulesChecked { state.rulesCheckedAt[serverID] = checkedAt }
            }
        }
    }

    // MARK: - Refused sign-ins

    /// Records how a sign-in went that a check tried, and returns the problem that stands now. While that one is
    /// paused for `marker` later checks do not sign in; nothing is known after `.notKnown`, so what was recorded
    /// stands. Also kept for a server without alerts, where nothing is ever posted for it.
    @discardableResult
    static func recordSignIn(
        _ outcome: BackgroundSignInOutcome, marker: String, host: String, serverID: UUID
    ) -> BackgroundSignInProblem? {
        guard outcome != .notKnown else { return nil }
        var problem: BackgroundSignInProblem?
        update { state in
            problem = .after(outcome, marker: marker, host: host, previous: state.signInProblems[serverID])
            state.signInProblems[serverID] = problem
        }
        return problem
    }

    /// The user saved another address or credential for the server, so the next check may offer it.
    static func signInChanged(serverID: UUID, addressChanged: Bool) {
        update { $0.signInChanged(for: serverID, addressChanged: addressChanged) }
    }

    /// The server has another address or account, so what its alerts, acknowledgements and check times say is about
    /// another endpoint. A check of the old one that is still running can write nothing back. Returns the finding IDs
    /// whose notifications are to be cleared.
    static func endpointChanged(serverID: UUID) -> [String] {
        var cleared: [String] = []
        update { state in
            cleared = Array(state.knownFaults(of: serverID).keys)
            state.forgetAlerts(of: serverID)
            endpointStamps[serverID] = bumpStamp()
        }
        return cleared
    }

    /// Whether the server got another address or account after the evaluation `stamp` began. `deliver` then
    /// posts nothing more, and clears an alert that was on its way.
    private static func isOfEarlierEndpoint(_ stamp: UInt64, serverID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (endpointStamps[serverID] ?? 0) > stamp
    }

    /// The user's own connection signed in: ends the pause and drops the alerts about it, silently, because
    /// the user is looking at the server. Returns the finding IDs whose notifications are to be cleared.
    static func signInWorked(serverID: UUID) -> [String] {
        var cleared: [String] = []
        update { state in
            state.signInProblems[serverID] = nil
            let rules = [BackgroundSignInRule.credentialRuleID, BackgroundSignInRule.hostKeyRuleID]
            cleared = state.knownFaults(of: serverID).filter { rules.contains($0.value.ruleID) }.map(\.key)
            guard !cleared.isEmpty else { return }
            // A check still posting one of these must not write it back.
            let mine = bumpStamp()
            for id in cleared {
                state.firing[serverID]?[id] = nil
                state.unannounced[serverID]?[id] = nil
                evaluationStamps[serverID, default: [:]][id] = mine
            }
            if state.firing[serverID]?.isEmpty == true { state.firing[serverID] = nil }
        }
        return cleared
    }

    /// Rules a foreground catch-up cannot judge: service rules without a successful service
    /// listing for the host (the in-memory list is empty before the first fetch, and an empty
    /// list is not a reading). They keep their firing state instead of "recovering".
    static func foregroundSkippedRuleIDs(rules: [HealthRule], hasServiceListing: Bool) -> Set<UUID> {
        guard !hasServiceListing else { return [] }
        return Set(rules.compactMap { rule -> UUID? in
            if case .serviceFailed = rule { return rule.id }
            return nil
        })
    }

    /// The foreground catch-up: decides from the findings the app can see, clears the delivered
    /// notifications of recovered findings and persists the result. Posts nothing, so a finding that
    /// is due a notification stays as persisted and the next background check posts it.
    /// `unevaluatedRuleIDs` are rules whose reading was not gathered: they keep their stored state.
    static func reconcileForeground(
        serverID: UUID, rules: [HealthRule], findings: [HealthFinding], hasServiceListing: Bool,
        unevaluatedRuleIDs: Set<UUID> = [],
        now: Date = .now, clearDelivered: ([String]) -> Void
    ) {
        let (stamp, seenState) = beginEvaluation()
        let seenOverrides = seenState.overrides[serverID] ?? [:]
        var decision = AlertDeliveryPolicy.decide(
            findings: findings,
            previouslyFiring: seenState.firing[serverID] ?? [:],
            overrides: seenOverrides,
            skippedRuleIDs: foregroundSkippedRuleIDs(rules: rules, hasServiceListing: hasServiceListing)
                .union(unevaluatedRuleIDs),
            recentlyRecovered: seenState.recentlyRecovered[serverID] ?? [:],
            unannounced: seenState.unannounced[serverID] ?? [:],
            now: now
        )
        // Nobody was told about these yet. Recording them as notified would silence the next
        // background check, so the firing entry and a lapsed snooze both stay as they were.
        for finding in decision.notify {
            decision.newFiring[finding.id] = seenState.firing[serverID]?[finding.id]
            if let lapsed = seenOverrides[finding.ruleID]?.snoozedUntil {
                decision.newOverrides[finding.ruleID, default: .init()].snoozedUntil = lapsed
            }
        }
        if !decision.recovered.isEmpty { clearDelivered(Array(decision.recovered.keys)) }
        applyEvaluation(
            serverID: serverID, decision: decision, seenOverrides: seenOverrides, checkedAt: nil, stamp: stamp)
    }

    // MARK: - Delivery (one notification at a time)

    /// Re-reads the current configuration and overrides right before a post: false
    /// when alerts for the server are now off, or the rule was snoozed,
    /// acknowledged or changed after the decision (of the evaluation `stamp`) was made.
    static func shouldPost(
        serverID: UUID, finding: HealthFinding, stamp: UInt64? = nil, now: Date = .now
    ) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard loadConfig().serverIDs.contains(serverID),
            !isStale(stamp, serverID: serverID, findingID: finding.id)
        else { return false }
        let state = loadState()
        let override = state.overrides[serverID]?[finding.ruleID]
        return !AlertLocalOverridePolicy.isSnoozed(override, now: now)
            && !AlertDeliveryPolicy.isCovered(finding, byAcknowledgementIn: override, firing: state.firing[serverID] ?? [:])
    }

    /// After `finding` was submitted: records it as firing and consumes the
    /// override the decision expired for its rule (unless the user changed it
    /// since). Does nothing if alerts for the server are now off, or a newer
    /// evaluation (than `stamp`) has changed this finding's entry since.
    static func markPosted(
        serverID: UUID, finding: HealthFinding, decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState], stamp: UInt64? = nil
    ) {
        update { state in
            guard loadConfig().serverIDs.contains(serverID),
                !isStale(stamp, serverID: serverID, findingID: finding.id)
            else { return }
            state.firing[serverID, default: [:]][finding.id] = decision.newFiring[finding.id]
            state.unannounced[serverID]?[finding.id] = nil
            var overrides = state.overrides[serverID] ?? [:]
            if overrides[finding.ruleID] == seenOverrides[finding.ruleID] {
                overrides[finding.ruleID] = decision.newOverrides[finding.ruleID]
            }
            state.overrides[serverID] = overrides.isEmpty ? nil : overrides
        }
    }

    /// After a recovered finding's delivered notification was cleared (and its
    /// recovery notice submitted): removes its firing entry, unless a newer
    /// evaluation (than `stamp`) has changed that entry since.
    static func markRecovered(serverID: UUID, findingID: String, stamp: UInt64? = nil) {
        update { state in
            guard !isStale(stamp, serverID: serverID, findingID: findingID) else { return }
            state.firing[serverID]?[findingID] = nil
            if state.firing[serverID]?.isEmpty == true { state.firing[serverID] = nil }
        }
    }

    /// Delivers one server's decision. Firing state is persisted per finding,
    /// only after that finding's post (or clear), so a cancelled run leaves
    /// every unsubmitted finding unannounced and the next cycle submits it. The same
    /// goes for a post that iOS refused (`post` returns false). The
    /// current state is re-read before each post, so a Snooze, an Acknowledge, a rule
    /// change or switching alerts off while an earlier post was suspended is honoured. A recovery is checked in the
    /// same way before its notification is cleared and its notice is posted.
    @MainActor
    static func deliver(
        serverID: UUID, decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState], notifyRecoveries: Bool,
        allRulesChecked: Bool = false, isCancelled: () -> Bool, stamp: UInt64? = nil,
        post: @MainActor (HealthFinding) async -> Bool,
        clearDelivered: @MainActor ([String]) -> Void,
        postRecovery: @MainActor (FiringAlert) async -> Void
    ) async {
        let stamp = stamp ?? beginEvaluation().stamp
        applyEvaluation(
            serverID: serverID, decision: decision, seenOverrides: seenOverrides,
            checkedAt: Date(), allRulesChecked: allRulesChecked, postsPending: true, stamp: stamp)
        for finding in decision.notify {
            guard shouldPost(serverID: serverID, finding: finding, stamp: stamp) else { continue }
            if await post(finding) {
                if isOfEarlierEndpoint(stamp, serverID: serverID) { return clearDelivered([finding.id]) }
                markPosted(
                    serverID: serverID, finding: finding, decision: decision, seenOverrides: seenOverrides, stamp: stamp)
            }
            if isCancelled() { return }
        }
        if isOfEarlierEndpoint(stamp, serverID: serverID) { return }
        for (findingID, alert) in decision.recovered {
            // A post above can suspend for long. A finding that a rule change or a newer evaluation has settled
            // since is no recovery of this check: nothing is cleared or announced for it (D85, D141).
            guard isCurrent(stamp, serverID: serverID, findingID: findingID) else { continue }
            clearDelivered([findingID])
            if notifyRecoveries, alert.severity != .info, !decision.silentRecoveryIDs.contains(findingID),
                isEnabled(serverID: serverID) {
                await postRecovery(alert)
            }
            markRecovered(serverID: serverID, findingID: findingID, stamp: stamp)
            if isCancelled() || isOfEarlierEndpoint(stamp, serverID: serverID) { return }
        }
    }

    // MARK: - Rule changes

    /// Drops the alerts the new rules no longer raise and returns their finding IDs, whose delivered
    /// notifications the caller clears. Without this the next check would announce them as resolved. After a rule
    /// was added or changed the last check no longer counts as one of every rule.
    static func rulesChanged(serverID: UUID, from old: [HealthRule], to new: [HealthRule]) -> [String] {
        changeChoices { $0.rulesChanged(serverID: serverID, from: old, to: new) }
        var outdated: Set<String> = []
        update { state in
            outdated = HealthRuleChange.outdatedFindingIDs(firing: state.knownFaults(of: serverID), from: old, to: new)
            // A check that is still running for the old rules must not write these entries back.
            let stamp = bumpStamp()
            for id in outdated {
                state.firing[serverID]?[id] = nil
                state.unannounced[serverID]?[id] = nil
                state.recentlyRecovered[serverID]?[id] = nil
                evaluationStamps[serverID, default: [:]][id] = stamp
            }
            for ruleID in HealthRuleChange.rulesToReset(from: old, to: new) {
                state.overrides[serverID]?[ruleID] = nil
            }
            if HealthRuleChange.needsCheck(from: old, to: new) { state.rulesCheckedAt[serverID] = nil }
        }
        return Array(outdated)
    }

    // MARK: - Overrides (driven by notification actions)

    // On the main actor like every other write of the app: saving announces the change to SwiftUI before it returns,
    // and SwiftUI may wait for the main thread. With the state lock held on another thread, the main thread could be
    // waiting for that lock, and the app would hang.

    @MainActor
    static func snoozeRule(serverID: UUID, ruleID: UUID, duration: TimeInterval, now: Date = .now) {
        update { state in
            var serverOverrides = state.overrides[serverID] ?? [:]
            serverOverrides[ruleID] = AlertLocalOverridePolicy.snooze(
                current: serverOverrides[ruleID],
                duration: duration,
                now: now
            )
            state.overrides[serverID] = serverOverrides
        }
    }

    @MainActor
    static func acknowledgeRule(serverID: UUID, ruleID: UUID, now: Date = .now) {
        update { state in
            var serverOverrides = state.overrides[serverID] ?? [:]
            serverOverrides[ruleID] = AlertLocalOverridePolicy.acknowledge(
                current: serverOverrides[ruleID],
                findingIDs: state.knownFaults(of: serverID).filter { $0.value.ruleID == ruleID }.map(\.key),
                now: now
            )
            state.overrides[serverID] = serverOverrides
        }
    }

    // MARK: - Codable plumbing

    private static func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
