import Foundation

// MARK: - Reachability rule identity

/// The implicit "server unreachable" rule used by background checks. It has a
/// fixed, well-known rule ID so firing state and snooze/acknowledge overrides
/// survive across runs without any user-configured rule backing it.
public enum BackgroundReachabilityRule {
    /// Fixed identity for the implicit reachability rule (not user-editable).
    public static let ruleID = UUID(
        uuid: (0xB6, 0xAC, 0x4E, 0x55, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01)
    )

    public static func finding(serverDisplayName: String) -> HealthFinding {
        HealthFinding(
            ruleID: ruleID,
            title: "Server unreachable",
            message: "\(serverDisplayName) did not answer on its SSH endpoint.",
            severity: .critical
        )
    }
}

// MARK: - Probe planning

/// An `httpCheck` rule whose URL is safe to probe from the phone itself.
public struct ExternalHTTPProbe: Equatable, Sendable {
    public var ruleID: UUID
    public var name: String
    public var url: String

    public init(ruleID: UUID, name: String, url: String) {
        self.ruleID = ruleID
        self.name = name
        self.url = url
    }
}

/// Split of one server's enabled rules into what the phone can check directly
/// (no SSH, works while the device is locked) versus what must run on the host
/// over an authenticated SSH session (only possible while the device is
/// unlocked, because credentials live in the WhenUnlockedThisDeviceOnly
/// Keychain tier).
public struct BackgroundProbePlan: Equatable, Sendable {
    public var externalHTTPProbes: [ExternalHTTPProbe]
    public var onHostRules: [HealthRule]

    public init(externalHTTPProbes: [ExternalHTTPProbe], onHostRules: [HealthRule]) {
        self.externalHTTPProbes = externalHTTPProbes
        self.onHostRules = onHostRules
    }

    public var externallyCoveredRuleIDs: Set<UUID> {
        Set(externalHTTPProbes.map(\.ruleID))
    }
}

public enum BackgroundProbePlanner {
    public static func plan(for rules: [HealthRule]) -> BackgroundProbePlan {
        var external: [ExternalHTTPProbe] = []
        var onHost: [HealthRule] = []

        for rule in rules where rule.enabled {
            if case .httpCheck(let id, let name, let url, _, _) = rule,
               isExternallyProbeable(urlString: url) {
                external.append(ExternalHTTPProbe(ruleID: id, name: name, url: url))
            } else {
                onHost.append(rule)
            }
        }

        return BackgroundProbePlan(externalHTTPProbes: external, onHostRules: onHost)
    }

    /// A URL is externally probeable when it plausibly resolves from anywhere:
    /// http(s) scheme and a public host. Loopback, RFC1918, link-local, CGNAT
    /// (which covers Tailscale's 100.64/10), ULA/IPv6-local, bare hostnames,
    /// and common internal DNS suffixes all stay on-host, where the check has
    /// identical semantics to the foreground "Evaluate Now" path.
    public static func isExternallyProbeable(urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let rawHost = url.host,
            !rawHost.isEmpty
        else {
            return false
        }

        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

        if host == "localhost" || host.hasSuffix(".localhost") { return false }

        let internalSuffixes = [".local", ".internal", ".lan", ".home", ".home.arpa", ".corp", ".intranet"]
        if internalSuffixes.contains(where: { host.hasSuffix($0) }) { return false }

        if host.contains(":") {
            // IPv6 literal.
            if host == "::1" { return false }
            if host.hasPrefix("fe80") { return false }
            if host.hasPrefix("fc") || host.hasPrefix("fd") { return false }
            return true
        }

        if let octets = ipv4Octets(host) {
            if octets[0] == 0 || octets[0] == 127 { return false }
            if octets[0] == 10 { return false }
            if octets[0] == 192, octets[1] == 168 { return false }
            if octets[0] == 172, (16...31).contains(octets[1]) { return false }
            if octets[0] == 169, octets[1] == 254 { return false }
            if octets[0] == 100, (64...127).contains(octets[1]) { return false }
            if octets == [255, 255, 255, 255] { return false }
            return true
        }

        // Bare single-label hostnames only resolve on the host's own resolver.
        guard host.contains(".") else { return false }
        return true
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets
    }
}

// MARK: - Evaluation

/// Why a TCP dial of a server's SSH endpoint ended the way it did.
public enum BackgroundDialOutcome: Equatable, Sendable {
    case connected
    case refused
    case timedOut
    case nameNotResolved
    case noRoute
    case cancelled

    /// Only a phone without a network or an address for this kind of route counts as `noRoute`. A host or
    /// router that says the server cannot be reached (EHOSTDOWN, EHOSTUNREACH) is an outage like silence:
    /// treating it as the phone's fault would hide a server that is down.
    public init(posixError code: Int32) {
        switch code {
        case ECONNREFUSED: self = .refused
        case ENETDOWN, ENETUNREACH, EADDRNOTAVAIL: self = .noRoute
        case ECANCELED: self = .cancelled
        default: self = .timedOut
        }
    }

    /// False when the dial failed on the phone's side (name lookup, routing) or was cancelled: that says
    /// nothing about the server, so it was not checked.
    public var judgesServer: Bool {
        switch self {
        case .connected, .refused, .timedOut: return true
        case .nameNotResolved, .noRoute, .cancelled: return false
        }
    }

    /// Alert text for an outcome that counts as unreachable, else nil.
    public func failureMessage(serverName: String) -> String? {
        switch self {
        case .refused: return "\(serverName): the SSH port refused the connection."
        case .timedOut: return "\(serverName): no answer from this device on the SSH endpoint."
        case .connected, .nameNotResolved, .noRoute, .cancelled: return nil
        }
    }
}

/// What the phone-side probes observed for one server during a wake cycle.
public struct BackgroundProbeOutcome: Equatable, Sendable {
    /// Whether the server's SSH endpoint accepted a TCP connection.
    public var sshReachable: Bool
    /// Results of phone-side HTTP probes, keyed by rule name (the key
    /// `HealthRuleEngine` matches against `HealthFacts.httpResults`).
    public var httpResults: [String: Bool]

    public init(sshReachable: Bool, httpResults: [String: Bool] = [:]) {
        self.sshReachable = sshReachable
        self.httpResults = httpResults
    }
}

/// Which on-host facts were gathered from a working tool this cycle. Needed
/// only for rules that fire on the ABSENCE of evidence: `portClosed` fires
/// when a port is missing from the open set, so a host lacking both `ss` and
/// `netstat` would otherwise false-alarm. Rules that need a numeric or HTTP
/// reading (`threshold`, `gpuThreshold`, on-host `httpCheck`) are fail-safe
/// too, and additionally reported as skipped by `BackgroundCheckEvaluator`
/// when that reading is nil, so they are never counted as evaluated.
public struct BackgroundFactCoverage: Equatable, Sendable {
    /// True when a working `ss`/`netstat` produced the open-port list.
    public var portsEnumerated: Bool
    /// True when `systemctl --failed` ran and exited successfully (the probe
    /// printed its end marker). An empty failed set is only a reading then;
    /// otherwise `serviceFailed` rules are reported as skipped.
    public var failedServicesEnumerated: Bool

    public init(portsEnumerated: Bool, failedServicesEnumerated: Bool = false) {
        self.portsEnumerated = portsEnumerated
        self.failedServicesEnumerated = failedServicesEnumerated
    }

    /// Used when no on-host facts were gathered at all (locked device); every
    /// absence-firing rule is then suppressed.
    public static let none = BackgroundFactCoverage(portsEnumerated: false, failedServicesEnumerated: false)
}

public enum BackgroundCheckEvaluator {
    /// Produces findings for one server from one background wake cycle.
    ///
    /// Fail-safe by construction: when the SSH endpoint is unreachable only the
    /// single reachability finding fires (no port/HTTP spam from a dead path),
    /// on-host rules are evaluated only when on-host facts were actually
    /// gathered, and absence-firing rules (`portClosed`) are dropped when their
    /// backing tool was unavailable — a missing prober yields fewer findings,
    /// never false ones.
    public static func findings(
        serverDisplayName: String,
        rules: [HealthRule],
        plan: BackgroundProbePlan,
        outcome: BackgroundProbeOutcome,
        onHostFacts: HealthFacts?,
        onHostCoverage: BackgroundFactCoverage = .none,
        firing: [UUID: HealthRuleSeverity] = [:]
    ) -> [HealthFinding] {
        evaluate(
            serverDisplayName: serverDisplayName, rules: rules, plan: plan, outcome: outcome,
            onHostFacts: onHostFacts, onHostCoverage: onHostCoverage, firing: firing
        ).findings
    }

    /// Same as `findings`, plus the IDs of the given rules that were NOT
    /// evaluated this cycle (missing facts). Pass `skippedRuleIDs` to
    /// `AlertDeliveryPolicy.decide` so they keep their state instead of
    /// "recovering".
    public static func evaluate(
        serverDisplayName: String,
        rules: [HealthRule],
        plan: BackgroundProbePlan,
        outcome: BackgroundProbeOutcome,
        onHostFacts: HealthFacts?,
        onHostCoverage: BackgroundFactCoverage = .none,
        firing: [UUID: HealthRuleSeverity] = [:]
    ) -> (findings: [HealthFinding], skippedRuleIDs: Set<UUID>) {
        guard outcome.sshReachable else {
            return ([BackgroundReachabilityRule.finding(serverDisplayName: serverDisplayName)],
                    Set(rules.map(\.id)))
        }

        var findings: [HealthFinding] = []
        var evaluated: Set<UUID> = []

        let externallyCovered = plan.externallyCoveredRuleIDs
        if !externallyCovered.isEmpty {
            let externalRules = rules.filter { externallyCovered.contains($0.id) }
            evaluated.formUnion(externalRules.map(\.id))
            findings += HealthRuleEngine.evaluate(
                rules: externalRules,
                facts: HealthFacts(httpResults: outcome.httpResults),
                firing: firing
            )
        }

        if let onHostFacts, !plan.onHostRules.isEmpty {
            let safeRules = plan.onHostRules.filter { rule in
                if case .portClosed = rule, !onHostCoverage.portsEnumerated {
                    return false
                }
                // A rule whose reading is absent was not evaluated: it must be
                // reported as skipped (never "evaluated, no finding", #11 class).
                return hasReading(for: rule, in: onHostFacts, coverage: onHostCoverage)
            }
            evaluated.formUnion(safeRules.map(\.id))
            findings += HealthRuleEngine.evaluate(rules: safeRules, facts: onHostFacts, firing: firing)
        }

        return (findings, Set(rules.map(\.id)).subtracting(evaluated))
    }

    /// False when the fact the rule reads was not gathered (no nvidia-smi, no
    /// parsable cpu/mem/disk sample, no HTTP client, a failed `systemctl`).
    /// `serviceFailed` and `portClosed` read sets whose emptiness is only a
    /// valid reading when the lister ran, which coverage records.
    static func hasReading(for rule: HealthRule, in facts: HealthFacts, coverage: BackgroundFactCoverage) -> Bool {
        switch rule {
        case .threshold(_, let metric, _, _, _):
            switch metric {
            case .cpu: return facts.cpuUsage != nil
            case .memory: return facts.memoryUsage != nil
            case .disk: return facts.diskUsage != nil
            }
        case .gpuThreshold: return facts.gpuUsage != nil
        case .httpCheck(_, let name, _, _, _): return facts.httpResults[name] != nil
        case .serviceFailed: return coverage.failedServicesEnumerated
        case .portClosed: return true
        }
    }
}

// MARK: - Delivery

/// A finding that was active at the end of a wake cycle, persisted so the next
/// cycle can distinguish new findings from ongoing ones.
public struct FiringAlert: Codable, Equatable, Sendable {
    public var ruleID: UUID
    public var title: String
    public var severity: HealthRuleSeverity
    /// The highest severity this alert has actually notified for in its current
    /// run (nil in state stored before re-notification control: treated as `severity`).
    public var notifiedSeverity: HealthRuleSeverity?
    /// When this alert last notified (nil in older stored state: no cooldown applies).
    public var lastNotifiedAt: Date?
    /// True when this run re-fired inside the cooldown and never notified: its
    /// notification state was inherited from the previous run's recovery, whose
    /// recovery was already announced, so this run recovers silently.
    public var inheritedFromRecovery: Bool?

    public init(
        ruleID: UUID, title: String, severity: HealthRuleSeverity,
        notifiedSeverity: HealthRuleSeverity? = nil, lastNotifiedAt: Date? = nil,
        inheritedFromRecovery: Bool? = nil
    ) {
        self.ruleID = ruleID
        self.title = title
        self.severity = severity
        self.notifiedSeverity = notifiedSeverity
        self.lastNotifiedAt = lastNotifiedAt
        self.inheritedFromRecovery = inheritedFromRecovery
    }
}

/// What the policy remembers about a finding that recovered, so a breach that
/// returns shortly afterwards does not notify a second time.
public struct RecoveredAlertMemory: Codable, Equatable, Sendable {
    public var notifiedSeverity: HealthRuleSeverity
    public var lastNotifiedAt: Date
    public var recoveredAt: Date

    public init(notifiedSeverity: HealthRuleSeverity, lastNotifiedAt: Date, recoveredAt: Date) {
        self.notifiedSeverity = notifiedSeverity
        self.lastNotifiedAt = lastNotifiedAt
        self.recoveredAt = recoveredAt
    }
}

/// Re-notification control, so a metric oscillating around a threshold, or a
/// critical -> warning -> critical swing, does not notify every time.
///
/// - Cooldown: after a finding notified, it notifies again only once it has
///   stayed recovered for `cooldown` (or, for a severity swing, once `cooldown`
///   has passed since it last notified). A genuinely higher severity than the
///   one already notified always notifies.
/// - Hysteresis: a firing threshold rule stays firing at its severity until
///   the reading falls `hysteresisFraction` of the threshold below it
///   (`HealthRuleEngine.evaluate(firing:)`).
public enum AlertReNotificationPolicy {
    public static let cooldown: TimeInterval = 10 * 60
    public static let hysteresisFraction: Double = 0.05

    /// The severity each rule is currently firing at, for `HealthRuleEngine.evaluate(firing:)`.
    public static func firingSeverities(_ firing: [String: FiringAlert]) -> [UUID: HealthRuleSeverity] {
        var result: [UUID: HealthRuleSeverity] = [:]
        for alert in firing.values {
            if let existing = result[alert.ruleID],
                AlertDeliveryPolicy.severityRank(existing) >= AlertDeliveryPolicy.severityRank(alert.severity) { continue }
            result[alert.ruleID] = alert.severity
        }
        return result
    }
}

public struct BackgroundAlertDecision: Equatable, Sendable {
    /// Findings that warrant a user-facing notification this cycle, sorted
    /// critical-first then by title.
    public var notify: [HealthFinding]
    /// Previously firing alerts that are no longer present, keyed by finding
    /// ID. Delivered notifications for these should always be cleared; whether
    /// a "recovered" notification is posted is the caller's configuration.
    public var recovered: [String: FiringAlert]
    /// The firing state to persist for the next cycle.
    public var newFiring: [String: FiringAlert]
    /// Override state to persist: expired snoozes are dropped, and
    /// acknowledgements clear automatically once their rule stops firing.
    public var newOverrides: [UUID: AlertLocalOverrideState]
    /// Recently recovered findings to persist for the cooldown.
    public var newRecentlyRecovered: [String: RecoveredAlertMemory]
    /// Recovered findings whose recovery was already announced for their last
    /// notification (a re-breach inside the cooldown that never notified): they
    /// clear silently, so a flapping rule cannot send a stream of recoveries.
    public var silentRecoveryIDs: Set<String>

    public init(
        notify: [HealthFinding],
        recovered: [String: FiringAlert],
        newFiring: [String: FiringAlert],
        newOverrides: [UUID: AlertLocalOverrideState],
        newRecentlyRecovered: [String: RecoveredAlertMemory] = [:],
        silentRecoveryIDs: Set<String> = []
    ) {
        self.notify = notify
        self.recovered = recovered
        self.newFiring = newFiring
        self.newOverrides = newOverrides
        self.newRecentlyRecovered = newRecentlyRecovered
        self.silentRecoveryIDs = silentRecoveryIDs
    }
}

public enum AlertDeliveryPolicy {
    public static func severityRank(_ severity: HealthRuleSeverity) -> Int {
        switch severity {
        case .info: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }

    /// Decides which findings become notifications by comparing the current
    /// cycle against the persisted firing state.
    ///
    /// Semantics:
    /// - A finding notifies when it is new, or when its severity escalated.
    /// - `.info` findings track in firing state but never notify.
    /// - A snoozed rule is suppressed AND excluded from firing state, so a
    ///   still-firing alert re-notifies on the first cycle after the snooze
    ///   expires.
    /// - An acknowledged rule is suppressed but stays in firing state ("I
    ///   know, stop alerting until it clears"); the acknowledgement clears
    ///   automatically once the rule stops firing.
    /// - `skippedRuleIDs` are rules this cycle could not evaluate (missing
    ///   facts): they keep their firing state and acknowledgement and are
    ///   never reported recovered.
    /// - Re-notification control (`AlertReNotificationPolicy`): a new finding
    ///   that recovered less than the cooldown ago, or an escalation back to a
    ///   severity already notified within the cooldown, tracks as firing but
    ///   does not notify again.
    public static func decide(
        findings: [HealthFinding],
        previouslyFiring: [String: FiringAlert],
        overrides: [UUID: AlertLocalOverrideState],
        skippedRuleIDs: Set<UUID> = [],
        recentlyRecovered: [String: RecoveredAlertMemory] = [:],
        now: Date = .now
    ) -> BackgroundAlertDecision {
        var notify: [HealthFinding] = []
        // Skipped rules keep their firing state, except while snoozed: a snoozed
        // rule stays out of firing state so it can notify again after the snooze.
        var newFiring = previouslyFiring.filter {
            skippedRuleIDs.contains($0.value.ruleID)
                && !AlertLocalOverridePolicy.isSnoozed(overrides[$0.value.ruleID], now: now)
        }
        let currentIDs = Set(findings.map(\.id))
        let currentRuleIDs = Set(findings.map(\.ruleID))

        for finding in findings {
            let override = overrides[finding.ruleID]
            if AlertLocalOverridePolicy.isSnoozed(override, now: now) { continue }

            let prior = previouslyFiring[finding.id]
            // A snooze that has run out is consumed by the first cycle that
            // evaluates the rule: a rule still firing then reminds once, even if
            // no cycle ran during the snooze (the firing entry is then still stored).
            let snoozeLapsed = override?.snoozedUntil != nil
            var isNewOrEscalated = snoozeLapsed || (prior.map {
                severityRank(finding.severity) > severityRank($0.severity)
            } ?? true)

            // What was last notified for this finding: from its firing entry, or
            // from the memory of its recovery.
            var notifiedSeverity = prior?.notifiedSeverity
            var lastNotifiedAt = prior?.lastNotifiedAt
            var inherited = prior?.inheritedFromRecovery ?? false
            if let prior {
                if prior.lastNotifiedAt != nil, notifiedSeverity == nil { notifiedSeverity = prior.severity }
            } else if let memory = recentlyRecovered[finding.id],
                now.timeIntervalSince(memory.recoveredAt) < AlertReNotificationPolicy.cooldown {
                notifiedSeverity = memory.notifiedSeverity
                lastNotifiedAt = memory.lastNotifiedAt
                inherited = true
            }
            if isNewOrEscalated, !snoozeLapsed,
                let notifiedSeverity, let lastNotifiedAt,
                severityRank(finding.severity) <= severityRank(notifiedSeverity),
                prior != nil
                    ? now.timeIntervalSince(lastNotifiedAt) < AlertReNotificationPolicy.cooldown
                    : true {
                isNewOrEscalated = false
            }

            let willNotify = isNewOrEscalated
                && finding.severity != .info
                && !AlertLocalOverridePolicy.isAcknowledged(override)
            if willNotify {
                notifiedSeverity = finding.severity
                lastNotifiedAt = now
                inherited = false
            }
            newFiring[finding.id] = FiringAlert(
                ruleID: finding.ruleID,
                title: finding.title,
                severity: finding.severity,
                notifiedSeverity: notifiedSeverity,
                lastNotifiedAt: lastNotifiedAt,
                inheritedFromRecovery: inherited ? true : nil
            )

            guard willNotify else { continue }
            notify.append(finding)
        }

        let recovered = previouslyFiring.filter {
            !currentIDs.contains($0.key) && !skippedRuleIDs.contains($0.value.ruleID)
        }

        // Remember recoveries for the cooldown, including while the finding fires
        // again inside it (that run's recovery is then silent); forget memories
        // that outlived it.
        var newRecentlyRecovered = recentlyRecovered.filter {
            now.timeIntervalSince($0.value.recoveredAt) < AlertReNotificationPolicy.cooldown
        }
        var silentRecoveryIDs: Set<String> = []
        for (id, alert) in recovered {
            guard let notifiedAt = alert.lastNotifiedAt else { continue }
            // This run never notified: its notification's recovery was already
            // announced. Keep the original recovery time, so the cooldown runs
            // from the first recovery and a flapping rule re-notifies at most
            // once per cooldown instead of being suppressed indefinitely.
            if alert.inheritedFromRecovery == true {
                silentRecoveryIDs.insert(id)
                continue
            }
            newRecentlyRecovered[id] = RecoveredAlertMemory(
                notifiedSeverity: alert.notifiedSeverity ?? alert.severity,
                lastNotifiedAt: notifiedAt, recoveredAt: now)
        }

        var newOverrides: [UUID: AlertLocalOverrideState] = [:]
        for (ruleID, state) in overrides {
            var kept = AlertLocalOverrideState()
            // A lapsed snooze survives cycles that skipped the rule, so the first
            // evaluated cycle can still consume it (see `snoozeLapsed`).
            if let until = state.snoozedUntil, until > now || skippedRuleIDs.contains(ruleID) {
                kept.snoozedUntil = until
            }
            if state.acknowledgedAt != nil, currentRuleIDs.contains(ruleID) || skippedRuleIDs.contains(ruleID) {
                kept.acknowledgedAt = state.acknowledgedAt
            }
            if kept != AlertLocalOverrideState() {
                newOverrides[ruleID] = kept
            }
        }

        notify.sort { lhs, rhs in
            if lhs.severity != rhs.severity {
                return severityRank(lhs.severity) > severityRank(rhs.severity)
            }
            return lhs.title < rhs.title
        }

        return BackgroundAlertDecision(
            notify: notify,
            recovered: recovered,
            newFiring: newFiring,
            newOverrides: newOverrides,
            newRecentlyRecovered: newRecentlyRecovered,
            silentRecoveryIDs: silentRecoveryIDs
        )
    }
}

// MARK: - Notification mapping

public enum BackgroundNotificationInterruption: String, Equatable, Sendable {
    case passive
    case active
    case timeSensitive
}

public enum BackgroundAlertSeverityMapping {
    public static func interruption(for severity: HealthRuleSeverity) -> BackgroundNotificationInterruption {
        switch severity {
        case .info: return .passive
        case .warning: return .active
        case .critical: return .timeSensitive
        }
    }
}

// MARK: - Persisted state

/// Cross-cycle background alerting state, persisted as JSON in standard
/// UserDefaults (BackgroundAlertStore); there is no app group. Contains no credentials and no command output — only rule
/// identities, titles, and severities.
public struct BackgroundAlertState: Codable, Equatable, Sendable {
    /// Active findings per server at the end of the last cycle.
    public var firing: [UUID: [String: FiringAlert]]
    /// Snooze/acknowledge overrides per server, keyed by rule ID.
    public var overrides: [UUID: [UUID: AlertLocalOverrideState]]
    /// When each server was last actually probed. Distinct from `lastRunAt`:
    /// a cycle whose time budget expires may run without reaching every server,
    /// so the UI must report this per-server time, not the global one.
    public var lastCheckedAt: [UUID: Date]
    public var lastRunAt: Date?
    /// Findings that recovered within the re-notification cooldown, per server.
    public var recentlyRecovered: [UUID: [String: RecoveredAlertMemory]]

    private enum CodingKeys: String, CodingKey {
        case firing, overrides, lastCheckedAt, lastRunAt, recentlyRecovered
    }

    /// Decodes state stored before `recentlyRecovered` existed (missing fields default).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firing = try c.decodeIfPresent([UUID: [String: FiringAlert]].self, forKey: .firing) ?? [:]
        overrides = try c.decodeIfPresent([UUID: [UUID: AlertLocalOverrideState]].self, forKey: .overrides) ?? [:]
        lastCheckedAt = try c.decodeIfPresent([UUID: Date].self, forKey: .lastCheckedAt) ?? [:]
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        recentlyRecovered = try c.decodeIfPresent(
            [UUID: [String: RecoveredAlertMemory]].self, forKey: .recentlyRecovered) ?? [:]
    }

    public init(
        firing: [UUID: [String: FiringAlert]] = [:],
        overrides: [UUID: [UUID: AlertLocalOverrideState]] = [:],
        lastCheckedAt: [UUID: Date] = [:],
        lastRunAt: Date? = nil,
        recentlyRecovered: [UUID: [String: RecoveredAlertMemory]] = [:]
    ) {
        self.recentlyRecovered = recentlyRecovered
        self.firing = firing
        self.overrides = overrides
        self.lastCheckedAt = lastCheckedAt
        self.lastRunAt = lastRunAt
    }
}

// MARK: - On-host facts gathering

/// Builds and parses the single composite command a background cycle runs on
/// the host (over the existing SSH transport) to gather exactly the facts the
/// enabled on-host rules need. One atomic command means facts are either all
/// gathered or all absent — `BackgroundCheckEvaluator` skips on-host rules
/// entirely when facts are absent, so a partial fetch can never produce false
/// "closed port" or "failed service" findings.
public enum BackgroundHostFactsPolicy {
    /// Returns nil when no enabled rule needs on-host facts.
    public static func command(for rules: [HealthRule]) throws -> String? {
        var needsCPU = false
        var needsMemory = false
        var needsDisk = false
        var needsFailedServices = false
        var needsGPU = false
        var ports: Set<Int> = []
        var httpChecks: [(name: String, url: String)] = []

        for rule in rules where rule.enabled {
            switch rule {
            case .threshold(_, let metric, _, _, _):
                switch metric {
                case .cpu: needsCPU = true
                case .memory: needsMemory = true
                case .disk: needsDisk = true
                }
            case .serviceFailed:
                needsFailedServices = true
            case .portClosed(_, let port, _, _):
                ports.insert(port)
            case .httpCheck(_, let name, let url, _, _):
                httpChecks.append((name, url))
            case .gpuThreshold:
                needsGPU = true
            }
        }

        guard needsCPU || needsMemory || needsDisk || needsFailedServices
            || needsGPU || !ports.isEmpty || !httpChecks.isEmpty
        else {
            return nil
        }

        var command = "set +e\n"

        if needsCPU {
            command += """
            printf '[CPU1]\\n'; cat /proc/stat 2>/dev/null | head -n 1
            sleep 1
            printf '[CPU2]\\n'; cat /proc/stat 2>/dev/null | head -n 1
            """
            command += "\n"
        }
        if needsMemory {
            command += "printf '[MEM]\\n'; cat /proc/meminfo 2>/dev/null\n"
        }
        if needsDisk {
            command += "printf '[DISK]\\n'; df -B1 -P / 2>/dev/null\n"
        }
        if needsFailedServices {
            // [FAILED_END] is printed only when systemctl exits 0, so an empty
            // listing from a failed or missing systemctl is never read as
            // "no failed services". --full stops systemd ellipsizing a long unit
            // name to the 80-column PTY (the exact rule name would then never
            // match); --no-pager keeps it from waiting on a terminal pager.
            command += """
            printf '[FAILED]\\n'
            if systemctl --failed --full --no-pager --plain --no-legend --type=service 2>/dev/null; then
              printf '[FAILED_END]\\n'
            fi
            """
            command += "\n"
        }
        if !ports.isEmpty {
            // PORTS_UNAVAILABLE distinguishes "no listener-enumeration tool" from
            // "tool ran, found these ports" so portClosed never false-fires on a
            // host without ss/netstat.
            command += """
            printf '[PORTS]\\n'
            if command -v ss >/dev/null 2>&1; then
              ss -H -ltn 2>/dev/null | awk '{print $4}' | awk -F: '{print $NF}' | sort -nu
            elif command -v netstat >/dev/null 2>&1; then
              netstat -ltn 2>/dev/null | awk 'NR>2 {print $4}' | awk -F: '{print $NF}' | sort -nu
            else
              printf 'PORTS_UNAVAILABLE\\n'
            fi
            """
            command += "\n"
        }
        if !httpChecks.isEmpty {
            command += "printf '[HTTP]\\n'\n"
            for check in httpChecks {
                // 'unavailable' (no HTTP client) is parsed as "unknown", not a
                // failure, so httpCheck never false-fires on a host without
                // curl/wget. curl's error text is dropped: in the PTY it would land
                // between the name and the word 'fail', and the line would not parse.
                // No certificate can be valid for a loopback address, so certificate
                // checks are off there only (the traffic never leaves the host).
                let isLoopback = isLoopbackHTTPS(check.url)
                let curlFlags = isLoopback ? "-kfsS" : "-fsS"
                let wgetFlags = "-q --timeout=5 --spider" + (isLoopback ? " --no-check-certificate" : "")
                command += """
                printf '%s\\t' \(try ShellArgument.quote(check.name))
                if command -v curl >/dev/null 2>&1; then
                  curl \(curlFlags) --connect-timeout 3 --max-time 5 \(try ShellArgument.quote(check.url)) >/dev/null 2>&1 && printf 'ok\\n' || printf 'fail\\n'
                elif command -v wget >/dev/null 2>&1; then
                  wget \(wgetFlags) \(try ShellArgument.quote(check.url)) >/dev/null 2>&1 && printf 'ok\\n' || printf 'fail\\n'
                else
                  printf 'unavailable\\n'
                fi
                """
                command += "\n"
            }
        }
        if needsGPU {
            command += """
            printf '[GPU]\\n'
            if command -v nvidia-smi >/dev/null 2>&1; then
              nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1
            fi
            """
            command += "\n"
        }

        return command
    }

    private static func isLoopbackHTTPS(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.scheme?.lowercased() == "https", let host = url.host?.lowercased()
        else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    public static func parse(_ raw: String) -> (facts: HealthFacts, coverage: BackgroundFactCoverage) {
        var section = ""
        var cpu1: [Double] = []
        var cpu2: [Double] = []
        var memTotal: Double?
        var memAvailable: Double?
        var diskUsage: Double?
        var failedServices: Set<String> = []
        var failedServicesEnumerated = false
        var ports: Set<Int> = []
        var portsRequested = false
        var portsUnavailable = false
        var httpResults: [String: Bool] = [:]
        var gpuUsage: Double?

        let markers: Set<String> = ["[CPU1]", "[CPU2]", "[MEM]", "[DISK]", "[FAILED]", "[FAILED_END]", "[PORTS]", "[HTTP]", "[GPU]"]

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if markers.contains(trimmed) {
                section = trimmed
                if trimmed == "[PORTS]" { portsRequested = true }
                if trimmed == "[FAILED_END]" { failedServicesEnumerated = true }
                continue
            }

            switch section {
            case "[CPU1]":
                if cpu1.isEmpty, let values = cpuStatValues(trimmed) { cpu1 = values }
            case "[CPU2]":
                if cpu2.isEmpty, let values = cpuStatValues(trimmed) { cpu2 = values }
            case "[MEM]":
                let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let value = Double(
                    parts[1].trimmingCharacters(in: .whitespaces)
                        .split(separator: " ").first.map(String.init) ?? ""
                )
                if parts[0] == "MemTotal" { memTotal = value }
                if parts[0] == "MemAvailable" { memAvailable = value }
            case "[DISK]":
                // df -P: Filesystem 1-blocks Used Available Capacity Mounted-on
                let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                guard parts.count >= 6, parts[4].hasSuffix("%"),
                      let percent = Double(parts[4].dropLast())
                else { continue }
                if diskUsage == nil { diskUsage = percent }
            case "[FAILED]":
                let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                // Some systemd versions prefix a bullet even with --plain.
                let unit = parts.first(where: { $0.hasSuffix(".service") })
                    ?? parts.first(where: { $0 != "●" && $0 != "*" })
                if let unit { failedServices.insert(unit) }
            case "[PORTS]":
                if trimmed == "PORTS_UNAVAILABLE" {
                    portsUnavailable = true
                } else if let port = Int(trimmed) {
                    ports.insert(port)
                }
            case "[HTTP]":
                let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                // 'unavailable' → unknown: leave the key absent so the engine,
                // which only fires on an explicit `false`, stays silent.
                switch parts[1] {
                case "ok": httpResults[parts[0]] = true
                case "fail": httpResults[parts[0]] = false
                default: break
                }
            case "[GPU]":
                if gpuUsage == nil, let value = Double(trimmed) { gpuUsage = value }
            default:
                continue
            }
        }

        var cpuUsage: Double?
        if cpu1.count >= 5, cpu2.count >= 5 {
            let total1 = cpu1.reduce(0, +)
            let total2 = cpu2.reduce(0, +)
            // idle (index 3) + iowait (index 4) count as not-busy.
            let idle1 = cpu1[3] + cpu1[4]
            let idle2 = cpu2[3] + cpu2[4]
            let totalDelta = total2 - total1
            if totalDelta > 0 {
                let busyDelta = totalDelta - (idle2 - idle1)
                cpuUsage = min(max((busyDelta / totalDelta) * 100, 0), 100)
            }
        }

        var memoryUsage: Double?
        if let memTotal, let memAvailable, memTotal > 0 {
            memoryUsage = min(max((1 - memAvailable / memTotal) * 100, 0), 100)
        }

        let facts = HealthFacts(
            cpuUsage: cpuUsage,
            memoryUsage: memoryUsage,
            diskUsage: diskUsage,
            failedServices: failedServices,
            openPorts: ports,
            httpResults: httpResults,
            gpuUsage: gpuUsage
        )
        let coverage = BackgroundFactCoverage(
            // A host running SSH always has a listener, so an empty list means the probe failed.
            portsEnumerated: portsRequested && !portsUnavailable && !ports.isEmpty,
            failedServicesEnumerated: failedServicesEnumerated
        )
        return (facts, coverage)
    }

    private static func cpuStatValues(_ line: String) -> [Double]? {
        let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first, first == "cpu" else { return nil }
        let values = parts.dropFirst().compactMap(Double.init)
        guard values.count >= 5 else { return nil }
        return Array(values)
    }
}
