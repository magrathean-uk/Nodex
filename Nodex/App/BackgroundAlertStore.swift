//
//  BackgroundAlertStore.swift
//  Nodex
//
//  Persistence for background alerting configuration and the cross-cycle state
//  `AlertDeliveryPolicy` needs (firing findings, snooze and acknowledge
//  overrides). It lives in standard UserDefaults (`NodexSystemSurfaceStorage`);
//  there is no app group and the entitlements file is empty. Stores no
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

    /// Drops servers that no longer exist; every other setting is left as saved now.
    static func removeServers(_ ids: Set<UUID>) {
        updateConfig { $0.serverIDs.removeAll(where: ids.contains) }
    }

    static func isEnabled(serverID: UUID) -> Bool {
        loadConfig().serverIDs.contains(serverID)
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

        if !enabled {
            update { state in
                state.firing[serverID] = nil
                state.overrides[serverID] = nil
            }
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

    /// The only way to change state: reads the persisted state at the time of
    /// the write, applies `body`, saves, all under one lock. A caller never
    /// saves a whole state it loaded earlier, so a snooze tapped while a
    /// background check was running is not overwritten by that check's save.
    static func update(_ body: (inout BackgroundAlertState) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        var state = loadState()
        body(&state)
        saveState(state)
    }

    /// Applies one server's evaluation: the fields the check owns (firing,
    /// last evaluation) plus the expiry the decision made of the overrides it
    /// saw. An override the user changed since (`seenOverrides`) is left as
    /// persisted, so a Snooze or Acknowledge tapped mid-check survives.
    ///
    /// Nothing is written for a server whose alerts are off at write time, so a
    /// check that was mid-probe when the user switched them off cannot bring its
    /// firing state back. With `postsPending`, entries for notifications not yet
    /// submitted (new or escalated findings, recoveries) and the overrides of the
    /// rules about to notify stay as persisted; `markPosted` and
    /// `markRecovered` settle them one by one after each submission.
    static func applyEvaluation(
        serverID: UUID,
        decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState],
        checkedAt: Date?,
        postsPending: Bool = false
    ) {
        update { state in
            guard loadConfig().serverIDs.contains(serverID) else { return }
            var firing = decision.newFiring
            var heldRules: Set<UUID> = []
            if postsPending {
                for id in decision.notify.map(\.id) + Array(decision.recovered.keys) {
                    firing[id] = state.firing[serverID]?[id]
                }
                heldRules = Set(decision.notify.map(\.ruleID))
            }
            state.firing[serverID] = firing.isEmpty ? nil : firing
            var overrides = state.overrides[serverID] ?? [:]
            for (ruleID, seen) in seenOverrides where overrides[ruleID] == seen && !heldRules.contains(ruleID) {
                overrides[ruleID] = decision.newOverrides[ruleID]
            }
            state.overrides[serverID] = overrides.isEmpty ? nil : overrides
            if let checkedAt { state.lastCheckedAt[serverID] = checkedAt }
        }
    }

    // MARK: - Delivery (one notification at a time)

    /// Re-reads the current configuration and overrides right before a post: false
    /// when alerts for the server are now off, or the rule was snoozed or
    /// acknowledged after the decision was made.
    static func shouldPost(serverID: UUID, finding: HealthFinding, now: Date = .now) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard loadConfig().serverIDs.contains(serverID) else { return false }
        let override = loadState().overrides[serverID]?[finding.ruleID]
        return !AlertLocalOverridePolicy.isSnoozed(override, now: now)
            && !AlertLocalOverridePolicy.isAcknowledged(override)
    }

    /// After `finding` was submitted: records it as firing and consumes the
    /// override the decision expired for its rule (unless the user changed it
    /// since). Does nothing if alerts for the server are now off.
    static func markPosted(
        serverID: UUID, finding: HealthFinding, decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState]
    ) {
        update { state in
            guard loadConfig().serverIDs.contains(serverID) else { return }
            state.firing[serverID, default: [:]][finding.id] = decision.newFiring[finding.id]
            var overrides = state.overrides[serverID] ?? [:]
            if overrides[finding.ruleID] == seenOverrides[finding.ruleID] {
                overrides[finding.ruleID] = decision.newOverrides[finding.ruleID]
            }
            state.overrides[serverID] = overrides.isEmpty ? nil : overrides
        }
    }

    /// After a recovered finding's delivered notification was cleared (and its
    /// recovery notice submitted): removes its firing entry.
    static func markRecovered(serverID: UUID, findingID: String) {
        update { state in
            state.firing[serverID]?[findingID] = nil
            if state.firing[serverID]?.isEmpty == true { state.firing[serverID] = nil }
        }
    }

    /// Delivers one server's decision. Firing state is persisted per finding,
    /// only after that finding's post (or clear), so a cancelled run leaves
    /// every unsubmitted finding not firing and the next cycle submits it. The
    /// current state is re-read before each post, so a Snooze, an Acknowledge or
    /// switching alerts off while an earlier post was suspended is honoured.
    @MainActor
    static func deliver(
        serverID: UUID, decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState], notifyRecoveries: Bool,
        isCancelled: () -> Bool,
        post: @MainActor (HealthFinding) async -> Void,
        clearDelivered: @MainActor ([String]) -> Void,
        postRecovery: @MainActor (FiringAlert) async -> Void
    ) async {
        applyEvaluation(
            serverID: serverID, decision: decision, seenOverrides: seenOverrides,
            checkedAt: Date(), postsPending: true)
        for finding in decision.notify {
            guard shouldPost(serverID: serverID, finding: finding) else { continue }
            await post(finding)
            markPosted(serverID: serverID, finding: finding, decision: decision, seenOverrides: seenOverrides)
            if isCancelled() { return }
        }
        for (findingID, alert) in decision.recovered {
            clearDelivered([findingID])
            if notifyRecoveries, alert.severity != .info, isEnabled(serverID: serverID) {
                await postRecovery(alert)
            }
            markRecovered(serverID: serverID, findingID: findingID)
            if isCancelled() { return }
        }
    }

    // MARK: - Overrides (driven by notification actions)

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

    static func acknowledgeRule(serverID: UUID, ruleID: UUID, now: Date = .now) {
        update { state in
            var serverOverrides = state.overrides[serverID] ?? [:]
            serverOverrides[ruleID] = AlertLocalOverridePolicy.acknowledge(
                current: serverOverrides[ruleID],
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
