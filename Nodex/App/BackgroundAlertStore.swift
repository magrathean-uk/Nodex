//
//  BackgroundAlertStore.swift
//  Nodex
//
//  App-group persistence for background alerting configuration and the
//  cross-cycle state `AlertDeliveryPolicy` needs (firing findings, snooze and
//  acknowledge overrides). Stores no credentials and no command output — only
//  server IDs, rule identities, titles, and severities.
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
            var state = loadState()
            state.firing[serverID] = nil
            state.overrides[serverID] = nil
            saveState(state)
        }
    }

    // MARK: - State

    static func loadState() -> BackgroundAlertState {
        decode(BackgroundAlertState.self, forKey: stateKey) ?? BackgroundAlertState()
    }

    static func saveState(_ state: BackgroundAlertState) {
        encode(state, forKey: stateKey)
    }

    // MARK: - Overrides (driven by notification actions)

    static func snoozeRule(serverID: UUID, ruleID: UUID, duration: TimeInterval, now: Date = .now) {
        var state = loadState()
        var serverOverrides = state.overrides[serverID] ?? [:]
        serverOverrides[ruleID] = AlertLocalOverridePolicy.snooze(
            current: serverOverrides[ruleID],
            duration: duration,
            now: now
        )
        state.overrides[serverID] = serverOverrides
        saveState(state)
    }

    static func acknowledgeRule(serverID: UUID, ruleID: UUID, now: Date = .now) {
        var state = loadState()
        var serverOverrides = state.overrides[serverID] ?? [:]
        serverOverrides[ruleID] = AlertLocalOverridePolicy.acknowledge(
            current: serverOverrides[ruleID],
            now: now
        )
        state.overrides[serverID] = serverOverrides
        saveState(state)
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
