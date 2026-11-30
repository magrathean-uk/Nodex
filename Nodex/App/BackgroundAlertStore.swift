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

    private static var defaults: UserDefaults {
        NodexSystemSurfaceStorage.defaults
    }

    // MARK: - Config

    static func loadConfig() -> Config {
        decode(Config.self, forKey: configKey) ?? Config()
    }

    static func saveConfig(_ config: Config) {
        encode(config, forKey: configKey)
    }

    static func isEnabled(serverID: UUID) -> Bool {
        loadConfig().serverIDs.contains(serverID)
    }

    static func setEnabled(_ enabled: Bool, serverID: UUID) {
        var config = loadConfig()
        var ids = Set(config.serverIDs)
        if enabled {
            ids.insert(serverID)
        } else {
            ids.remove(serverID)
        }
        config.serverIDs = ids.sorted { $0.uuidString < $1.uuidString }
        saveConfig(config)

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
    static func applyEvaluation(
        serverID: UUID,
        decision: BackgroundAlertDecision,
        seenOverrides: [UUID: AlertLocalOverrideState],
        checkedAt: Date?
    ) {
        update { state in
            state.firing[serverID] = decision.newFiring.isEmpty ? nil : decision.newFiring
            var overrides = state.overrides[serverID] ?? [:]
            for (ruleID, seen) in seenOverrides where overrides[ruleID] == seen {
                overrides[ruleID] = decision.newOverrides[ruleID]
            }
            state.overrides[serverID] = overrides.isEmpty ? nil : overrides
            if let checkedAt { state.lastCheckedAt[serverID] = checkedAt }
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
