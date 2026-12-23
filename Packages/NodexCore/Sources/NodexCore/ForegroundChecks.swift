import Foundation

// MARK: - Foreground Health Rules evaluation (#34)

public enum HealthRuleUnavailableReason: String, Equatable, Sendable {
    /// The server was not connected, so nothing could be read.
    case notConnected
    /// The connected probe itself failed.
    case probeFailed
    /// The probe ran but the reading this rule needs was not produced.
    case noReading
    /// The host has no working `ss`/`netstat`, so an empty port list is not evidence.
    case portsNotEnumerated
    /// `systemctl --failed` did not run successfully.
    case servicesNotListed
    /// The container runtime is missing, or its list needs sudo.
    case containersNotListed
}

public struct UnevaluatedHealthRule: Equatable, Sendable {
    public var ruleID: UUID
    public var reason: HealthRuleUnavailableReason

    public init(ruleID: UUID, reason: HealthRuleUnavailableReason) {
        self.ruleID = ruleID
        self.reason = reason
    }
}

public struct ForegroundHealthOutcome: Equatable, Sendable {
    public var findings: [HealthFinding]
    public var unevaluated: [UnevaluatedHealthRule]
    public var evaluatedRuleIDs: Set<UUID>
    public var checkedAt: Date

    /// True only when at least one rule ran and none were left unevaluated.
    public var isComplete: Bool { unevaluated.isEmpty && !evaluatedRuleIDs.isEmpty }
}

public enum ForegroundHealthEvaluator {
    /// Evaluates the enabled rules from facts that were actually gathered. A rule
    /// whose backing reading is missing is reported in `unevaluated` and never
    /// produces a finding, so an offline host or a failed probe cannot invent a
    /// closed port or a recovery. `facts == nil` means nothing was gathered.
    public static func evaluate(
        rules: [HealthRule],
        facts: HealthFacts?,
        coverage: BackgroundFactCoverage,
        unavailable: HealthRuleUnavailableReason?,
        checkedAt: Date,
        firing: [UUID: HealthRuleSeverity] = [:]
    ) -> ForegroundHealthOutcome {
        let enabled = rules.filter(\.enabled)
        guard let facts else {
            return ForegroundHealthOutcome(
                findings: [],
                unevaluated: enabled.map { .init(ruleID: $0.id, reason: unavailable ?? .probeFailed) },
                evaluatedRuleIDs: [],
                checkedAt: checkedAt)
        }
        var runnable: [HealthRule] = []
        var unevaluated: [UnevaluatedHealthRule] = []
        for rule in enabled {
            if let reason = missingReason(for: rule, facts: facts, coverage: coverage) {
                unevaluated.append(.init(ruleID: rule.id, reason: reason))
            } else {
                runnable.append(rule)
            }
        }
        return ForegroundHealthOutcome(
            findings: HealthRuleEngine.evaluate(rules: runnable, facts: facts, firing: firing),
            unevaluated: unevaluated,
            evaluatedRuleIDs: Set(runnable.map(\.id)),
            checkedAt: checkedAt)
    }

    private static func missingReason(
        for rule: HealthRule, facts: HealthFacts, coverage: BackgroundFactCoverage
    ) -> HealthRuleUnavailableReason? {
        switch rule {
        case .portClosed: return coverage.portsEnumerated ? nil : .portsNotEnumerated
        case .serviceFailed, .anyServiceFailed: return coverage.failedServicesEnumerated ? nil : .servicesNotListed
        case .containerDown where !coverage.containersEnumerated: return .containersNotListed
        default:
            return BackgroundCheckEvaluator.hasReading(for: rule, in: facts, coverage: coverage) ? nil : .noReading
        }
    }
}

// MARK: - Overview alerts check state (#33)

public struct AlertsCheckStatus: Equatable, Sendable {
    public var lastSuccess: Date?
    public var windowMinutes: Int?
    public var failure: String?
    public var isChecking: Bool
    /// What the last successful check could not see.
    public var gaps: AlertsCheckGaps
    /// The journal is read with sudo, and no password that works is known.
    public var needsSudoPassword = false

    public init(
        lastSuccess: Date? = nil, windowMinutes: Int? = nil, failure: String? = nil, isChecking: Bool = false,
        gaps: AlertsCheckGaps = AlertsCheckGaps()
    ) {
        self.lastSuccess = lastSuccess
        self.windowMinutes = windowMinutes
        self.failure = failure
        self.isChecking = isChecking
        self.gaps = gaps
    }

    /// Whether the journal should be read again: never read, failed, or older than `interval`.
    public func isDue(after interval: TimeInterval, now: Date = .now) -> Bool {
        guard failure == nil, let lastSuccess else { return true }
        let age = now.timeIntervalSince(lastSuccess)
        return age < 0 || age >= interval
    }

    public enum Summary: Equatable, Sendable {
        case unchecked
        case checking
        /// `lastChecked` is the earlier successful reading, kept so its age can be shown.
        case failed(message: String, lastChecked: Date?)
        case checked(at: Date, windowMinutes: Int, active: Int, resolved: Int, isRefreshing: Bool)
    }

    public func summary(active: Int, resolved: Int) -> Summary {
        // While a retry runs, an earlier reading stays marked as out of date until the retry succeeds.
        if let failure, !isChecking || lastSuccess != nil { return .failed(message: failure, lastChecked: lastSuccess) }
        guard let lastSuccess, let windowMinutes else { return isChecking ? .checking : .unchecked }
        return .checked(at: lastSuccess, windowMinutes: windowMinutes, active: active, resolved: resolved,
                        isRefreshing: isChecking)
    }
}

public enum AlertsDisclosurePolicy {
    public static let inlineLimit = 20

    public static func needsSeeAll(total: Int) -> Bool { total > inlineLimit }

    public struct Counts: Equatable, Sendable {
        public var active: Int
        public var resolved: Int
        public init(active: Int, resolved: Int) {
            self.active = active
            self.resolved = resolved
        }
    }

    public static func counts(resolvedFlags: [Bool]) -> Counts {
        let resolved = resolvedFlags.filter { $0 }.count
        return Counts(active: resolvedFlags.count - resolved, resolved: resolved)
    }
}

/// Screens that want the alerts poll. It runs while any owner holds it, so one
/// screen leaving cannot stop the poll another still needs.
public struct PollOwnerSet: Equatable, Sendable {
    private var owners: Set<String> = []
    public init() {}
    public var isEmpty: Bool { owners.isEmpty }

    /// True when this is the first owner (the poll should start).
    public mutating func add(_ owner: String) -> Bool {
        let wasEmpty = owners.isEmpty
        return owners.insert(owner).inserted && wasEmpty
    }

    /// True when this released the last owner (the poll should stop).
    public mutating func remove(_ owner: String) -> Bool {
        owners.remove(owner) != nil && owners.isEmpty
    }
}
