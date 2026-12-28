import Foundation
import NodexCore
import SwiftUI

extension AlertLocalState {
    fileprivate init(_ state: AlertLocalOverrideState) {
        self.init(acknowledgedAt: state.acknowledgedAt, snoozedUntil: state.snoozedUntil)
    }

    fileprivate var policyState: AlertLocalOverrideState {
        AlertLocalOverrideState(acknowledgedAt: acknowledgedAt, snoozedUntil: snoozedUntil)
    }
}

extension AppViewModel {
    /// The alerts to list, and the snoozed ones, which are counted apart and can be woken. One look at the clock per
    /// alert decides, so an alert whose snooze ends meanwhile is in one of the two and never in neither.
    var alertsBySnooze: (listed: [AlertItem], snoozed: [AlertItem]) {
        var listed: [AlertItem] = []
        var snoozed: [AlertItem] = []
        for alert in alerts {
            if alert.isSnoozedAway { snoozed.append(alert) } else { listed.append(alert) }
        }
        return (listed, snoozed)
    }

    func loadAlertOverrides() {
        guard
            let data = UserDefaults.standard.data(forKey: userDefaultsAlertOverridesKey),
            let decoded = try? JSONDecoder().decode([UUID: [String: AlertLocalState]].self, from: data)
        else {
            alertOverridesByServerID = [:]
            return
        }
        alertOverridesByServerID = decoded.mapValues { overrides in
            AlertLocalOverridePolicy.migratingKeys(overrides.mapValues { $0.policyState })
                .mapValues { AlertLocalState($0) }
        }
    }

    func saveAlertOverrides() {
        guard let data = try? JSONEncoder().encode(alertOverridesByServerID) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsAlertOverridesKey)
    }

    // The sheet these actions belong to can still be open when a Shortcut has selected another server. Each one
    // names the server its alert came from, and nothing is stored for a different one.

    func acknowledgeAlert(_ alert: AlertItem, expectedServerID: UUID, now: Date = .now) {
        mutateAlertOverride(for: alert, expectedServerID: expectedServerID) { current in
            AlertLocalState(AlertLocalOverridePolicy.acknowledge(current: current?.policyState, now: now))
        }
    }

    func snoozeAlert(_ alert: AlertItem, duration: TimeInterval, expectedServerID: UUID, now: Date = .now) {
        mutateAlertOverride(for: alert, expectedServerID: expectedServerID) { current in
            AlertLocalState(
                AlertLocalOverridePolicy.snooze(current: current?.policyState, duration: duration, now: now))
        }
    }

    func clearAlertOverride(_ alert: AlertItem, expectedServerID: UUID) {
        mutateAlertOverride(for: alert, expectedServerID: expectedServerID) { _ in nil }
    }

    /// After a successful check: drops the overrides that ended with it.
    func settleAlertOverrides(for serverID: UUID, now: Date) {
        guard let overrides = alertOverridesByServerID[serverID] else { return }
        let history = alertHistoryByServerID[serverID] ?? [:]
        let resolvedKeys = Set(history.filter { $0.value.isResolved }.keys)
        let settled = AlertLocalOverridePolicy.afterCheck(
            overrides.mapValues { $0.policyState },
            openKeys: Set(history.keys).subtracting(resolvedKeys),
            resolvedKeys: resolvedKeys,
            sawWholeJournal: alertsCheck.gaps.isEmpty,
            now: now
        ).mapValues { AlertLocalState($0) }
        guard settled != overrides else { return }
        alertOverridesByServerID[serverID] = settled.isEmpty ? nil : settled
        saveAlertOverrides()
    }

    func applyAlertOverridesForSelectedServer() {
        guard let serverID = selectedServerID else { return }
        let overrides = alertOverridesByServerID[serverID] ?? [:]

        if var history = alertHistoryByServerID[serverID] {
            for key in history.keys {
                history[key]?.localState = overrides[key]
            }
            alertHistoryByServerID[serverID] = history
        }

        alerts = alerts.map { alert in
            var copy = alert
            copy.localState = overrides[Self.alertKey(for: alert)]
            return copy
        }
    }

    private func mutateAlertOverride(
        for alert: AlertItem,
        expectedServerID: UUID,
        update: (AlertLocalState?) -> AlertLocalState?
    ) {
        guard selectedServerID == expectedServerID else { return }
        let key = Self.alertKey(for: alert)
        var overrides = alertOverridesByServerID[expectedServerID] ?? [:]
        overrides[key] = update(overrides[key])
        alertOverridesByServerID[expectedServerID] = overrides.isEmpty ? nil : overrides
        saveAlertOverrides()
        applyAlertOverridesForSelectedServer()
    }

    nonisolated static func alertKey(for alert: AlertItem) -> String {
        AlertLocalOverridePolicy.key(
            service: alert.serviceName, category: alert.category.rawValue, message: alert.message)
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
