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

        return isPublicHost(rawHost)
    }

    /// Whether an address plausibly means the same machine on every network. The other addresses only work on
    /// their own network or VPN, so from this device a silent one says nothing about the server.
    public static func isPublicHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // The dot of the DNS root: "nas.home.arpa." is the same name as "nas.home.arpa".
        if host.hasSuffix(".") { host.removeLast() }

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

/// Why a dial of a server's SSH endpoint ended the way it did.
public enum BackgroundDialOutcome: Equatable, Sendable {
    /// The port opened and an SSH server named itself.
    case connected
    /// The port opened, but nothing on it spoke SSH: a hung server, or a proxy in front of one that is off.
    case sshNotAnswering
    /// The port opened and closed again at once, before a greeting. That is what sshd does with a new connection
    /// while too many others are signing in (MaxStartups), so it is no outage, but nothing was checked either.
    case closedAtOnce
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
        case .connected, .closedAtOnce, .sshNotAnswering, .refused, .timedOut: return true
        case .nameNotResolved, .noRoute, .cancelled: return false
        }
    }

    /// True when the server counts as reachable.
    public var isReachable: Bool { self == .connected || self == .closedAtOnce }

    /// The fixed rules this dial says nothing about: they keep their state. A proxy can close at once as well when
    /// the server behind it is off, so an earlier outage is not over yet.
    public var unjudgedRuleIDs: Set<UUID> {
        self == .closedAtOnce ? [BackgroundReachabilityRule.ruleID] : []
    }

    /// The same for one address. Away from its network or VPN, a private address leads nowhere or to another
    /// device, so a failed dial counts only if the user asked for that (`alertsWhenPrivateHostIsSilent`).
    public func judgesServer(host: String, alertsWhenPrivateHostIsSilent: Bool) -> Bool {
        guard judgesServer else { return false }
        return self == .connected || alertsWhenPrivateHostIsSilent || BackgroundProbePlanner.isPublicHost(host)
    }

    /// Alert text for an outcome that counts as unreachable, else nil.
    public func failureMessage(serverName: String) -> String? {
        switch self {
        case .refused: return "\(serverName): the SSH port refused the connection."
        case .sshNotAnswering: return "\(serverName): the SSH port is open, but SSH does not answer."
        case .timedOut: return "\(serverName): no answer from this device on the SSH endpoint."
        case .connected, .closedAtOnce, .nameNotResolved, .noRoute, .cancelled: return nil
        }
    }
}

/// What Health Rules says about the check of a server from this device; it agrees with
/// `BackgroundDialOutcome.judgesServer(host:alertsWhenPrivateHostIsSilent:)`.
public enum BackgroundReachabilityNote {
    /// `dependsOnNetwork`: the address only works on its own network or VPN.
    public static func text(dependsOnNetwork: Bool, alertsWhenSilent: Bool) -> String {
        let ownNetwork = "Checked from this device. This address only works on its own network or VPN"
        let notChecked = " If this device cannot look up the name or has no route to it, the server counts as not checked."
        switch (dependsOnNetwork, alertsWhenSilent) {
        case (false, _):
            return "Checked from this device, even while it is locked. A server that does not answer counts as unreachable."
                + notChecked
        case (true, false):
            return ownNetwork + ", so a server that does not answer counts as not checked, and no alert appears."
        case (true, true):
            return ownNetwork + ", but a server that does not answer counts as unreachable, also when this device is elsewhere."
                + notChecked
        }
    }
}

/// What the phone-side probes observed for one server during a wake cycle.
public struct BackgroundProbeOutcome: Equatable, Sendable {
    /// Whether an SSH server answered on the server's SSH endpoint.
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
    /// True when the container runtime listed its containers and exited successfully. A container missing from
    /// the list is only gone then.
    public var containersEnumerated: Bool

    public init(
        portsEnumerated: Bool, failedServicesEnumerated: Bool = false, containersEnumerated: Bool = false
    ) {
        self.portsEnumerated = portsEnumerated
        self.failedServicesEnumerated = failedServicesEnumerated
        self.containersEnumerated = containersEnumerated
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
            // A probe that never ran left no result, so its rule was not evaluated.
            let externalRules = rules.filter {
                externallyCovered.contains($0.id)
                    && hasReading(for: $0, in: HealthFacts(httpResults: outcome.httpResults), coverage: .none)
            }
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
        case .serviceFailed, .anyServiceFailed: return coverage.failedServicesEnumerated
        case .containerDown(_, let name, _, _):
            return coverage.containersEnumerated && facts.containers[name] != .unknown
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

    /// A finding that has not notified.
    init(_ finding: HealthFinding) {
        self.init(ruleID: finding.ruleID, title: finding.title, severity: finding.severity)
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

    /// Whether `date`, a notification or a recovery, is recent enough to hold back another notification. One dated
    /// ahead of the clock is not: until the clock caught up with it, a new fault would stay silent.
    static func isWithinCooldown(_ date: Date, now: Date) -> Bool {
        now.timeIntervalSince(date) < cooldown && !ClockPolicy.isAhead(date, of: now)
    }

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
    /// Recovered findings that clear without a note: their recovery was already
    /// announced for their last notification (a re-breach inside the cooldown that
    /// never notified), so a flapping rule cannot send a stream of recoveries; or
    /// their rule is gone, which says nothing about the fault.
    public var silentRecoveryIDs: Set<String>
    /// Findings that no notification has reported yet: those in `notify` until they are posted, and earlier ones
    /// that this cycle could not check again. They are known faults, but they do not count as firing.
    public var newUnannounced: [String: FiringAlert]

    public init(
        notify: [HealthFinding],
        recovered: [String: FiringAlert],
        newFiring: [String: FiringAlert],
        newOverrides: [UUID: AlertLocalOverrideState],
        newRecentlyRecovered: [String: RecoveredAlertMemory] = [:],
        silentRecoveryIDs: Set<String> = [],
        newUnannounced: [String: FiringAlert] = [:]
    ) {
        self.notify = notify
        self.recovered = recovered
        self.newFiring = newFiring
        self.newOverrides = newOverrides
        self.newRecentlyRecovered = newRecentlyRecovered
        self.silentRecoveryIDs = silentRecoveryIDs
        self.newUnannounced = newUnannounced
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

    /// Every rule that can raise an alert for a server with these rules: its own and the fixed ones.
    public static func ruleIDsInForce(_ rules: [HealthRule]) -> Set<UUID> {
        Set(rules.map(\.id)).union([
            BackgroundReachabilityRule.ruleID, BackgroundSignInRule.credentialRuleID, BackgroundSignInRule.hostKeyRuleID,
        ])
    }

    /// Whether an acknowledgement of the finding's rule covers this finding. A rule can raise one finding per
    /// failed unit: a unit that fails while another one is acknowledged is news, also when that one recovered
    /// meanwhile. An older acknowledgement does not name its findings; then it covers what is firing.
    public static func isCovered(
        _ finding: HealthFinding, byAcknowledgementIn override: AlertLocalOverrideState?,
        firing: [String: FiringAlert]
    ) -> Bool {
        guard AlertLocalOverridePolicy.isAcknowledged(override) else { return false }
        if let covered = override?.acknowledgedFindingIDs { return covered.contains(finding.id) }
        return firing[finding.id] != nil || !firing.values.contains { $0.ruleID == finding.ruleID }
    }

    /// Decides which findings become notifications by comparing the current
    /// cycle against the persisted firing state.
    ///
    /// Semantics:
    /// - A finding notifies when it is new, or when its severity escalated.
    /// - `.info` findings track in firing state but never notify.
    /// - A snoozed rule is suppressed. An alert that was already firing stays in
    ///   firing state, so its recovery is still noticed; a finding first seen
    ///   during the snooze does not enter it. Either notifies on the first cycle
    ///   after the snooze expires if it still fires.
    /// - An acknowledged rule is suppressed but stays in firing state ("I
    ///   know, stop alerting until it clears"); the acknowledgement clears
    ///   automatically once the acknowledged findings are gone. For a rule with one
    ///   finding per unit it covers only what was firing (`isCovered`).
    /// - `configuredRuleIDs` are the rules in force. A firing alert of any other
    ///   rule clears silently: the rule went away, not necessarily the fault.
    /// - `skippedRuleIDs` are rules this cycle could not evaluate (missing
    ///   facts): they keep their firing state and acknowledgement and are
    ///   never reported recovered.
    /// - `unannounced` are findings whose notification iOS has not shown. Each is
    ///   still new, so it notifies again; when it is gone it is dropped without a
    ///   recovery, because nobody was told about it.
    /// - Re-notification control (`AlertReNotificationPolicy`): a new finding
    ///   that recovered less than the cooldown ago, or an escalation back to a
    ///   severity already notified within the cooldown, tracks as firing but
    ///   does not notify again.
    public static func decide(
        findings: [HealthFinding],
        previouslyFiring: [String: FiringAlert],
        overrides: [UUID: AlertLocalOverrideState],
        skippedRuleIDs: Set<UUID> = [],
        configuredRuleIDs: Set<UUID>? = nil,
        recentlyRecovered: [String: RecoveredAlertMemory] = [:],
        unannounced: [String: FiringAlert] = [:],
        now: Date = .now
    ) -> BackgroundAlertDecision {
        var notify: [HealthFinding] = []
        var newUnannounced = unannounced.filter { skippedRuleIDs.contains($0.value.ruleID) }
        // Skipped rules keep their firing state.
        var newFiring = previouslyFiring.filter { skippedRuleIDs.contains($0.value.ruleID) }
        let currentIDs = Set(findings.map(\.id))
        let currentRuleIDs = Set(findings.map(\.ruleID))

        for finding in findings {
            let override = overrides[finding.ruleID]
            let prior = previouslyFiring[finding.id]
            if AlertLocalOverridePolicy.isSnoozed(override, now: now) {
                // Kept as it was notified: without the entry nothing would show that the fault ended.
                if var kept = prior {
                    kept.severity = finding.severity
                    newFiring[finding.id] = kept
                }
                if unannounced[finding.id] != nil { newUnannounced[finding.id] = FiringAlert(finding) }
                continue
            }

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
                AlertReNotificationPolicy.isWithinCooldown(memory.recoveredAt, now: now),
                !ClockPolicy.isAhead(memory.lastNotifiedAt, of: now) {
                notifiedSeverity = memory.notifiedSeverity
                lastNotifiedAt = memory.lastNotifiedAt
                inherited = true
            }
            if isNewOrEscalated, !snoozeLapsed,
                let notifiedSeverity, let lastNotifiedAt,
                severityRank(finding.severity) <= severityRank(notifiedSeverity),
                prior != nil
                    ? AlertReNotificationPolicy.isWithinCooldown(lastNotifiedAt, now: now)
                    : true {
                isNewOrEscalated = false
            }

            let willNotify = isNewOrEscalated
                && finding.severity != .info
                && !isCovered(finding, byAcknowledgementIn: override, firing: previouslyFiring)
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
            newUnannounced[finding.id] = FiringAlert(finding)
        }

        let recovered = previouslyFiring.filter {
            !currentIDs.contains($0.key) && !skippedRuleIDs.contains($0.value.ruleID)
        }

        // Remember recoveries for the cooldown, including while the finding fires
        // again inside it (that run's recovery is then silent); forget memories
        // that outlived it.
        var newRecentlyRecovered = recentlyRecovered.filter {
            AlertReNotificationPolicy.isWithinCooldown($0.value.recoveredAt, now: now)
        }
        var silentRecoveryIDs: Set<String> = []
        for (id, alert) in recovered {
            if let configuredRuleIDs, !configuredRuleIDs.contains(alert.ruleID) {
                silentRecoveryIDs.insert(id)
                continue
            }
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
                // Each finding leaves the acknowledgement when it recovers, and the last one ends it. An older
                // acknowledgement gets its findings here, while the ones it covers are still stored as firing.
                var covered = state.acknowledgedFindingIDs
                if !skippedRuleIDs.contains(ruleID) {
                    let firing = previouslyFiring.filter { $0.value.ruleID == ruleID }.keys.sorted()
                    covered = (covered ?? (firing.isEmpty ? nil : firing))?.filter(currentIDs.contains)
                }
                if covered?.isEmpty != true {
                    kept.acknowledgedAt = state.acknowledgedAt
                    kept.acknowledgedFindingIDs = covered
                }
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
            silentRecoveryIDs: silentRecoveryIDs,
            newUnannounced: newUnannounced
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
    /// When each server was last actually probed. There is no time for the whole run: a cycle whose time budget
    /// expires may run without reaching every server.
    public var lastCheckedAt: [UUID: Date]
    /// Nothing sets or reads it any more. State stored by older versions holds it.
    public var lastRunAt: Date?
    /// Findings that recovered within the re-notification cooldown, per server.
    public var recentlyRecovered: [UUID: [String: RecoveredAlertMemory]]
    /// The last check of each server that evaluated every enabled rule. `lastCheckedAt` also moves when only
    /// the connection could be checked.
    public var rulesCheckedAt: [UUID: Date] = [:]
    /// How the last sign-in without the user went wrong, per server. Every automatic check reads and writes it, so
    /// it does not depend on whether alerts are on.
    public var signInProblems: [UUID: BackgroundSignInProblem] = [:]
    /// Findings per server that no notification has reported, because iOS shows none or the run ended first.
    /// Kept apart from `firing`, so that the next check still announces them and none of them "recovers".
    public var unannounced: [UUID: [String: FiringAlert]] = [:]

    /// Every fault that is known for a server, announced or not, by finding ID.
    public func knownFaults(of serverID: UUID) -> [String: FiringAlert] {
        (firing[serverID] ?? [:]).merging(unannounced[serverID] ?? [:]) { $1 }
    }

    private enum CodingKeys: String, CodingKey {
        case firing, overrides, lastCheckedAt, lastRunAt, recentlyRecovered, rulesCheckedAt, signInProblems
        case unannounced
    }

    /// Decodes state stored before the later fields existed (missing fields default).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firing = try c.decodeIfPresent([UUID: [String: FiringAlert]].self, forKey: .firing) ?? [:]
        overrides = try c.decodeIfPresent([UUID: [UUID: AlertLocalOverrideState]].self, forKey: .overrides) ?? [:]
        lastCheckedAt = try c.decodeIfPresent([UUID: Date].self, forKey: .lastCheckedAt) ?? [:]
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        recentlyRecovered = try c.decodeIfPresent(
            [UUID: [String: RecoveredAlertMemory]].self, forKey: .recentlyRecovered) ?? [:]
        rulesCheckedAt = try c.decodeIfPresent([UUID: Date].self, forKey: .rulesCheckedAt) ?? [:]
        signInProblems = try c.decodeIfPresent(
            [UUID: BackgroundSignInProblem].self, forKey: .signInProblems) ?? [:]
        unannounced = try c.decodeIfPresent([UUID: [String: FiringAlert]].self, forKey: .unannounced) ?? [:]
    }

    /// Drops everything kept for a server that was deleted.
    public mutating func forget(_ serverID: UUID) {
        forgetAlerts(of: serverID)
        signInProblems[serverID] = nil
    }

    /// The user saved another address or credential. What was refused before says nothing about it, even when the
    /// marker matches again, because Keychain IDs are used in turn. A host key is the same with another credential.
    public mutating func signInChanged(for serverID: UUID, addressChanged: Bool) {
        if !addressChanged, signInProblems[serverID]?.outcome.isAboutHostKey == true { return }
        signInProblems[serverID] = nil
    }

    /// Drops what the alerts of a server need, once they are switched off. A refused sign-in stays known.
    public mutating func forgetAlerts(of serverID: UUID) {
        firing[serverID] = nil
        overrides[serverID] = nil
        lastCheckedAt[serverID] = nil
        recentlyRecovered[serverID] = nil
        rulesCheckedAt[serverID] = nil
        unannounced[serverID] = nil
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
