import Foundation
import NodexCore

/// The app's one way to the saved health rules, for the screens and the background check, so both always evaluate
/// the same ones. `HealthRuleStore` in NodexCore keeps them; this adds the defaults and the alert bookkeeping.
enum HealthRuleStorage {
    static func defaultRules() -> [HealthRule] {
        HealthRulePackPolicy.pack(id: .baseline).rules
    }

    static func probeDefaults() -> [HealthRule] {
        [
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        ]
    }

    static func load(for serverID: UUID?) -> [HealthRule] {
        guard let serverID else { return defaultRules() }
        return HealthRuleStore.load(for: serverID)
    }

    /// Saves the rules of one server. Alerts the new rules no longer raise go with their delivered notifications,
    /// so that the next check does not call them resolved.
    @MainActor
    static func save(_ rules: [HealthRule], for serverID: UUID?) {
        guard let serverID else { return }
        let previous = HealthRuleStore.load(for: serverID)
        guard rules != previous else { return }
        HealthRuleStore.save(rules, for: [serverID])
        let outdated = BackgroundAlertStore.rulesChanged(serverID: serverID, from: previous, to: rules)
        NotificationService.shared.clearDelivered(serverID: serverID, findingIDs: outdated)
        guard HealthRuleChange.needsCheck(from: previous, to: rules) else { return }
        let now = Date()
        Task { await HealthWidgetCacheWriter.shared.markPartial(checkedBy: [serverID: now]) }
    }
}
