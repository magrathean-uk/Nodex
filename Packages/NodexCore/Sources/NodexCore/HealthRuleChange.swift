import Foundation

/// What a change of a server's health rules leaves behind in its stored alerts.
public enum HealthRuleChange {
    /// Firing alerts that the new rules can no longer raise in the same way. They are dropped when the rules are
    /// saved: left to the next check they would read as recovered, although nobody looked at the fault.
    public static func outdatedFindingIDs(
        firing: [String: FiringAlert], from old: [HealthRule], to new: [HealthRule]
    ) -> Set<String> {
        Set(firing.filter { _, alert in
            // The reachability rule is in no list and never changes.
            guard let before = old.first(where: { $0.id == alert.ruleID }) else { return false }
            guard let after = new.first(where: { $0.id == alert.ruleID }), after.enabled else { return true }
            guard case .anyServiceFailed(_, let excluding, _, _) = after else { return after != before }
            // One finding per unit: only a unit that is excluded now, or has a rule of its own, is affected.
            let left = excluding + new.compactMap { rule -> String? in
                guard case .serviceFailed(_, let serviceName, _, true) = rule else { return nil }
                return serviceName
            }
            return left.contains { HealthRuleEngine.failedServiceTitle($0) == alert.title }
        }.keys)
    }

    /// True when the last check is no full answer for the new rules. A rule is in force that no earlier check can
    /// have read: a new one, or one with other values. Or the last rule in force went, so that only the connection
    /// is checked from now on.
    public static func needsCheck(from old: [HealthRule], to new: [HealthRule]) -> Bool {
        if new.contains(where: { $0.enabled && !old.contains($0) }) { return true }
        return old.contains(where: \.enabled) && !new.contains(where: \.enabled)
    }

    /// Rules whose snooze or acknowledgement ends: they are gone, or watch something else now.
    public static func rulesToReset(from old: [HealthRule], to new: [HealthRule]) -> Set<UUID> {
        Set(old.filter { before in
            new.first { $0.id == before.id }?.subject != before.subject
        }.map(\.id))
    }
}

/// The "Alert me" switch of one service or container.
public enum HealthRuleSwitch: Hashable, Sendable {
    case service(String)
    case container(String)

    /// True when an enabled rule sends a notification about this service or container. An informational rule
    /// reports it without one. A service with a rule of its own is left to that rule, as in `HealthRuleEngine`.
    public func isOn(in rules: [HealthRule]) -> Bool {
        let own = rules.filter { $0.enabled && isNamed(in: $0) }
        guard own.isEmpty else { return own.contains { !$0.isInformational } }
        guard case .service(let unit) = self else { return false }
        return rules.contains { rule in
            guard case .anyServiceFailed(_, let excluding, _, true) = rule else { return false }
            return !rule.isInformational && !excluding.contains(unit)
        }
    }

    public func setting(_ on: Bool, in rules: [HealthRule]) -> [HealthRule] {
        guard on != isOn(in: rules) else { return rules }
        guard on else {
            // The rule for all services stays in force for the others, and for this one too if it never notifies.
            return rules.filter { !isNamed(in: $0) }.map { excludingUnit(from: $0) }
        }
        if case .service(let unit) = self,
            rules.contains(where: { $0.enabled && $0.subject == "anyService" && !$0.isInformational }),
            !rules.contains(where: { $0.enabled && isNamed(in: $0) }) {
            return rules.map { rule in
                guard case .anyServiceFailed(let id, let excluding, let severity, true) = rule else { return rule }
                return .anyServiceFailed(
                    id: id, excluding: excluding.filter { $0 != unit }, severity: severity, enabled: true)
            }
        }
        if rules.contains(where: isNamed(in:)) {
            return rules.map { isNamed(in: $0) ? $0.settingEnabled(true).raisedToNotify() : $0 }
        }
        switch self {
        case .service(let unit):
            return rules + [.serviceFailed(id: UUID(), serviceName: unit, severity: .critical, enabled: true)]
        case .container(let name):
            return rules + [.containerDown(id: UUID(), name: name, severity: .critical, enabled: true)]
        }
    }

    private func isNamed(in rule: HealthRule) -> Bool {
        switch (self, rule) {
        case (.service(let unit), .serviceFailed(_, let serviceName, _, _)): return unit == serviceName
        case (.container(let name), .containerDown(_, let container, _, _)): return name == container
        default: return false
        }
    }

    private func excludingUnit(from rule: HealthRule) -> HealthRule {
        guard case .service(let unit) = self,
            case .anyServiceFailed(let id, let excluding, let severity, true) = rule,
            !rule.isInformational, !excluding.contains(unit)
        else { return rule }
        return .anyServiceFailed(id: id, excluding: excluding + [unit], severity: severity, enabled: true)
    }
}

private extension HealthRule {
    /// True for a service or container rule whose findings never notify (`AlertDeliveryPolicy`).
    var isInformational: Bool {
        switch self {
        case .serviceFailed(_, _, .info, _), .anyServiceFailed(_, _, .info, _), .containerDown(_, _, .info, _):
            return true
        default:
            return false
        }
    }

    /// An informational rule of one service or container at the severity that a new rule of the switch has.
    func raisedToNotify() -> HealthRule {
        switch self {
        case .serviceFailed(let id, let serviceName, .info, let enabled):
            return .serviceFailed(id: id, serviceName: serviceName, severity: .critical, enabled: enabled)
        case .containerDown(let id, let name, .info, let enabled):
            return .containerDown(id: id, name: name, severity: .critical, enabled: enabled)
        default:
            return self
        }
    }
}
