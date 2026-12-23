import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func loadAlertOverrides() {
        guard
            let data = UserDefaults.standard.data(forKey: userDefaultsAlertOverridesKey),
            let decoded = try? JSONDecoder().decode([UUID: [String: AlertLocalState]].self, from: data)
        else {
            alertOverridesByServerID = [:]
            return
        }
        alertOverridesByServerID = decoded
    }

    func saveAlertOverrides() {
        guard let data = try? JSONEncoder().encode(alertOverridesByServerID) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsAlertOverridesKey)
    }

    func acknowledgeAlert(_ alert: AlertItem, now: Date = .now) {
        mutateAlertOverride(for: alert, now: now) { current in
            let next = AlertLocalOverridePolicy.acknowledge(
                current: current.map { .init(acknowledgedAt: $0.acknowledgedAt, snoozedUntil: $0.snoozedUntil) },
                now: now
            )
            return AlertLocalState(acknowledgedAt: next.acknowledgedAt, snoozedUntil: next.snoozedUntil)
        }
    }

    func snoozeAlert(_ alert: AlertItem, duration: TimeInterval, now: Date = .now) {
        mutateAlertOverride(for: alert, now: now) { current in
            let next = AlertLocalOverridePolicy.snooze(
                current: current.map { .init(acknowledgedAt: $0.acknowledgedAt, snoozedUntil: $0.snoozedUntil) },
                duration: duration,
                now: now
            )
            return AlertLocalState(acknowledgedAt: next.acknowledgedAt, snoozedUntil: next.snoozedUntil)
        }
    }

    func clearAlertOverride(_ alert: AlertItem) {
        guard let serverID = selectedServerID else { return }
        let key = Self.alertKey(for: alert)
        alertOverridesByServerID[serverID]?[key] = nil
        if alertOverridesByServerID[serverID]?.isEmpty == true {
            alertOverridesByServerID[serverID] = nil
        }
        saveAlertOverrides()
        applyAlertOverridesForSelectedServer(now: .now)
    }

    func applyAlertOverridesForSelectedServer(now: Date = .now) {
        guard let serverID = selectedServerID else { return }
        let overrides = alertOverridesByServerID[serverID] ?? [:]

        if var history = alertHistoryByServerID[serverID] {
            for key in history.keys {
                history[key]?.localState = overrides[key]
            }
            alertHistoryByServerID[serverID] = history
        }

        alerts = alerts.compactMap { alert in
            var copy = alert
            copy.localState = overrides[Self.alertKey(for: alert)]
            return copy.localState?.isSnoozed(now: now) == true ? nil : copy
        }
    }

    private func mutateAlertOverride(
        for alert: AlertItem,
        now: Date,
        update: (AlertLocalState?) -> AlertLocalState
    ) {
        guard let serverID = selectedServerID else { return }
        let key = Self.alertKey(for: alert)
        var overrides = alertOverridesByServerID[serverID] ?? [:]
        overrides[key] = update(overrides[key])
        alertOverridesByServerID[serverID] = overrides
        saveAlertOverrides()
        applyAlertOverridesForSelectedServer(now: now)
    }

    nonisolated static func alertKey(for alert: AlertItem) -> String {
        let service = alert.serviceName ?? "system"
        return "\(service)|\(alert.category.rawValue)|\(alert.message)"
    }

    nonisolated static func maxSeverity(_ lhs: AlertSeverity, _ rhs: AlertSeverity) -> AlertSeverity {
        let rank: (AlertSeverity) -> Int = { severity in
            switch severity {
            case .info: return 0
            case .warning: return 1
            case .critical: return 2
            }
        }
        return rank(lhs) >= rank(rhs) ? lhs : rhs
    }
}
