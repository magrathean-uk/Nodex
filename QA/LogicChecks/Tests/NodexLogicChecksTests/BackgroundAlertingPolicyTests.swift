import Foundation
import Testing

@testable import NodexLogicChecks

/// Regression guards for the background-alerting policy layer.
///
/// The security contract these encode: SSH credentials live in a
/// WhenUnlocked-only Keychain tier and that NEVER changes for background
/// alerting. A background wake on a locked device therefore gathers only
/// phone-side facts (TCP reachability, public-URL HTTP probes); on-host rules
/// evaluate only when on-host facts were actually fetched. Fewer facts must
/// always mean fewer findings — never false ones.
struct BackgroundProbePlannerTests {

    private func httpRule(url: String, enabled: Bool = true) -> HealthRule {
        .httpCheck(id: UUID(), name: "check", url: url, severity: .critical, enabled: enabled)
    }

    // MARK: - URL classification: external (publicly resolvable)

    @Test func publicDomainIsExternal() {
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://example.com/health"))
    }

    @Test func publicDomainWithPortIsExternal() {
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "http://status.example.co.uk:8080/ping"))
    }

    @Test func publicIPv4IsExternal() {
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://203.0.113.10/"))
    }

    @Test func octet172OutsidePrivateRangeIsExternal() {
        // 172.16/12 spans 172.16–172.31 only.
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://172.32.0.1/"))
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://172.15.0.1/"))
    }

    @Test func globalIPv6IsExternal() {
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://[2001:db8::1]/health"))
    }

    // MARK: - URL classification: on-host only

    @Test func loopbackStaysOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "https://127.0.0.1/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://127.99.3.4:8080/x"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://localhost/health"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://api.localhost/health"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://[::1]/health"))
    }

    @Test func rfc1918StaysOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://10.0.0.5/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://192.168.1.10:3000/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://172.16.0.1/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://172.31.255.254/"))
    }

    @Test func linkLocalAndCGNATStayOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://169.254.1.1/"))
        // CGNAT 100.64/10 also covers Tailscale addresses.
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://100.64.0.1/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://100.127.255.254/"))
    }

    @Test func cgnatBoundaryIsExact() {
        // 100.63 and 100.128 sit outside 100.64/10.
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "http://100.63.0.1/"))
        #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "http://100.128.0.1/"))
    }

    @Test func localIPv6RangesStayOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://[fe80::1]/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://[fd12:3456::1]/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://[fc00::1]/"))
    }

    @Test func internalDNSSuffixesStayOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "https://nas.local/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "https://git.internal/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "https://printer.lan/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "https://router.home.arpa/"))
    }

    @Test func bareHostnameStaysOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "http://webserver/health"))
    }

    @Test func nonHTTPSchemesAndGarbageStayOnHost() {
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "ftp://example.com/"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "file:///etc/passwd"))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: ""))
        #expect(!BackgroundProbePlanner.isExternallyProbeable(urlString: "not a url"))
    }

    // MARK: - Plan splitting

    @Test func publicHTTPRuleGoesExternal() {
        let rule = httpRule(url: "https://example.com/health")
        let plan = BackgroundProbePlanner.plan(for: [rule])
        #expect(plan.externalHTTPProbes.count == 1)
        #expect(plan.externalHTTPProbes.first?.ruleID == rule.id)
        #expect(plan.onHostRules.isEmpty)
    }

    @Test func loopbackHTTPRuleStaysOnHost() {
        let rule = httpRule(url: "https://127.0.0.1/")
        let plan = BackgroundProbePlanner.plan(for: [rule])
        #expect(plan.externalHTTPProbes.isEmpty)
        #expect(plan.onHostRules == [rule])
    }

    @Test func nonHTTPRuleKindsAlwaysStayOnHost() {
        let rules: [HealthRule] = [
            .threshold(id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true),
            .serviceFailed(id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true),
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true),
        ]
        let plan = BackgroundProbePlanner.plan(for: rules)
        #expect(plan.externalHTTPProbes.isEmpty)
        #expect(plan.onHostRules == rules)
    }

    @Test func disabledRulesAreDroppedEntirely() {
        let rules: [HealthRule] = [
            httpRule(url: "https://example.com/", enabled: false),
            .portClosed(id: UUID(), port: 80, severity: .warning, enabled: false),
        ]
        let plan = BackgroundProbePlanner.plan(for: rules)
        #expect(plan.externalHTTPProbes.isEmpty)
        #expect(plan.onHostRules.isEmpty)
    }
}

struct BackgroundCheckEvaluatorTests {

    private let cpuRule = HealthRule.threshold(
        id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true)
    private let portRule = HealthRule.portClosed(
        id: UUID(), port: 443, severity: .warning, enabled: true)

    private func externalHTTPRule() -> HealthRule {
        .httpCheck(id: UUID(), name: "site", url: "https://example.com/", severity: .critical, enabled: true)
    }

    @Test func unreachableServerYieldsSingleCriticalFinding() {
        let rules = [cpuRule, portRule, externalHTTPRule()]
        let plan = BackgroundProbePlanner.plan(for: rules)
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: rules,
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: false, httpResults: ["site": false]),
            onHostFacts: HealthFacts(cpuUsage: 99, openPorts: [])
        )
        // No port/HTTP spam from a dead path — exactly one reachability alert.
        #expect(findings.count == 1)
        #expect(findings.first?.ruleID == BackgroundReachabilityRule.ruleID)
        #expect(findings.first?.severity == .critical)
        #expect(findings.first?.message.contains("web-01") == true)
    }

    @Test func reachableAndHealthyYieldsNoFindings() {
        let rules = [externalHTTPRule()]
        let plan = BackgroundProbePlanner.plan(for: rules)
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: rules,
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true, httpResults: ["site": true]),
            onHostFacts: nil
        )
        #expect(findings.isEmpty)
    }

    @Test func failedExternalHTTPProbeFires() {
        let rule = externalHTTPRule()
        let plan = BackgroundProbePlanner.plan(for: [rule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [rule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true, httpResults: ["site": false]),
            onHostFacts: nil
        )
        #expect(findings.count == 1)
        #expect(findings.first?.ruleID == rule.id)
    }

    @Test func unprobedExternalHTTPDoesNotFire() {
        // Probe never produced a result (e.g. cancelled) → absent key → no finding.
        let rule = externalHTTPRule()
        let plan = BackgroundProbePlanner.plan(for: [rule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [rule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true, httpResults: [:]),
            onHostFacts: nil
        )
        #expect(findings.isEmpty)
    }

    @Test func onHostRulesAreSkippedWithoutFacts() {
        // Locked device: no SSH facts. Port rule must NOT fire even though no
        // open-ports data exists — that is the central fail-safe.
        let rules = [cpuRule, portRule]
        let plan = BackgroundProbePlanner.plan(for: rules)
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: rules,
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: nil
        )
        #expect(findings.isEmpty)
    }

    @Test func onHostRulesEvaluateWithFacts() {
        let rules = [cpuRule, portRule]
        let plan = BackgroundProbePlanner.plan(for: rules)
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: rules,
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: HealthFacts(cpuUsage: 97, openPorts: [22, 443])
        )
        #expect(findings.count == 1)
        #expect(findings.first?.severity == .critical)
        #expect(findings.first?.title.contains("CPU") == true)
    }

    @Test func portClosedFiresWhenProbedAndMissing() {
        let plan = BackgroundProbePlanner.plan(for: [portRule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [portRule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: HealthFacts(openPorts: [22, 80]),
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: true)
        )
        #expect(findings.count == 1)
        #expect(findings.first?.ruleID == portRule.id)
    }

    @Test func portClosedIsSuppressedWhenPortsNotEnumerated() {
        // Host lacks ss AND netstat: openPorts is empty but UNKNOWN, not
        // "nothing listening". portClosed must NOT fire — the fail-safe.
        let plan = BackgroundProbePlanner.plan(for: [portRule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [portRule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: HealthFacts(openPorts: []),
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: false)
        )
        #expect(findings.isEmpty)
    }

    @Test func thresholdStillFiresEvenWhenPortsNotEnumerated() {
        // Coverage only gates portClosed; a present CPU value must still fire.
        let plan = BackgroundProbePlanner.plan(for: [cpuRule, portRule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [cpuRule, portRule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: HealthFacts(cpuUsage: 99, openPorts: []),
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: false)
        )
        #expect(findings.count == 1)
        #expect(findings.first?.title.contains("CPU") == true)
    }

    @Test func defaultCoverageSuppressesPortClosed() {
        // The .none default (used when no on-host facts gathered) must not fire
        // portClosed even if a caller passes an empty-ports facts object.
        let plan = BackgroundProbePlanner.plan(for: [portRule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [portRule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: HealthFacts(openPorts: [])
        )
        #expect(findings.isEmpty)
    }
}

struct AlertDeliveryPolicyTests {

    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    private func finding(
        ruleID: UUID = UUID(),
        title: String = "CPU threshold",
        severity: HealthRuleSeverity = .warning
    ) -> HealthFinding {
        HealthFinding(ruleID: ruleID, title: title, message: "msg", severity: severity)
    }

    @Test func newFindingNotifies() {
        let f = finding()
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: [:], overrides: [:], now: now)
        #expect(decision.notify == [f])
        #expect(decision.newFiring[f.id]?.severity == .warning)
        #expect(decision.recovered.isEmpty)
    }

    @Test func ongoingFindingDoesNotRenotify() {
        let f = finding()
        let prior = [f.id: FiringAlert(ruleID: f.ruleID, title: f.title, severity: .warning)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: prior, overrides: [:], now: now)
        #expect(decision.notify.isEmpty)
        #expect(decision.newFiring.keys.contains(f.id))
    }

    @Test func escalationRenotifies() {
        let ruleID = UUID()
        let f = finding(ruleID: ruleID, severity: .critical)
        let prior = [f.id: FiringAlert(ruleID: ruleID, title: f.title, severity: .warning)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: prior, overrides: [:], now: now)
        #expect(decision.notify == [f])
        #expect(decision.newFiring[f.id]?.severity == .critical)
    }

    @Test func deescalationIsSilentButUpdatesState() {
        let ruleID = UUID()
        let f = finding(ruleID: ruleID, severity: .warning)
        let prior = [f.id: FiringAlert(ruleID: ruleID, title: f.title, severity: .critical)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: prior, overrides: [:], now: now)
        #expect(decision.notify.isEmpty)
        #expect(decision.newFiring[f.id]?.severity == .warning)
    }

    @Test func infoFindingsTrackButNeverNotify() {
        let f = finding(severity: .info)
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: [:], overrides: [:], now: now)
        #expect(decision.notify.isEmpty)
        #expect(decision.newFiring.keys.contains(f.id))
    }

    @Test func faultFirstSeenDuringASnoozeIsSuppressedAndNotFiring() {
        let f = finding()
        let overrides = [
            f.ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)
        ]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: [:], overrides: overrides, now: now)
        #expect(decision.notify.isEmpty)
        // Excluded from firing so the first post-snooze cycle treats it as new.
        #expect(!decision.newFiring.keys.contains(f.id))
        // Active snooze is retained.
        #expect(decision.newOverrides[f.ruleID]?.snoozedUntil != nil)
    }

    @Test func expiredSnoozeRenotifiesAndDropsOverride() {
        let f = finding()
        let snoozed = AlertLocalOverridePolicy.snooze(
            current: nil, duration: 3600, now: now.addingTimeInterval(-7200))
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: [:], overrides: [f.ruleID: snoozed], now: now)
        #expect(decision.notify == [f])
        #expect(decision.newOverrides[f.ruleID] == nil)
    }

    @Test func acknowledgedRuleIsSuppressedButStaysFiring() {
        let f = finding()
        let overrides = [f.ruleID: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: [:], overrides: overrides, now: now)
        #expect(decision.notify.isEmpty)
        #expect(decision.newFiring.keys.contains(f.id))
        // Ack persists while the rule keeps firing.
        #expect(decision.newOverrides[f.ruleID]?.acknowledgedAt != nil)
    }

    @Test func acknowledgementClearsOnceRuleRecovers() {
        let ruleID = UUID()
        let overrides = [ruleID: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [], previouslyFiring: [:], overrides: overrides, now: now)
        #expect(decision.newOverrides[ruleID] == nil)
    }

    @Test func recoveryIsDetectedAndStateDropped() {
        let ruleID = UUID()
        let prior = [
            "\(ruleID.uuidString)|CPU threshold": FiringAlert(
                ruleID: ruleID, title: "CPU threshold", severity: .critical)
        ]
        let decision = AlertDeliveryPolicy.decide(
            findings: [], previouslyFiring: prior, overrides: [:], now: now)
        #expect(decision.recovered.count == 1)
        #expect(decision.newFiring.isEmpty)
    }

    @Test func stillFiringAlertIsNotRecovered() {
        let f = finding()
        let prior = [f.id: FiringAlert(ruleID: f.ruleID, title: f.title, severity: .warning)]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: prior, overrides: [:], now: now)
        #expect(decision.recovered.isEmpty)
    }

    @Test func snoozedButStillFiringAlertIsNotReportedRecovered() {
        // Snooze silences the finding, but it is still present this cycle: it
        // must not be announced as "recovered".
        let f = finding()
        let prior = [f.id: FiringAlert(ruleID: f.ruleID, title: f.title, severity: .warning)]
        let overrides = [
            f.ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)
        ]
        let decision = AlertDeliveryPolicy.decide(
            findings: [f], previouslyFiring: prior, overrides: overrides, now: now)
        #expect(decision.recovered.isEmpty)
    }

    @Test func notificationsSortCriticalFirstThenTitle() {
        let a = finding(title: "Zeta", severity: .warning)
        let b = finding(title: "Alpha", severity: .critical)
        let c = finding(title: "Beta", severity: .warning)
        let decision = AlertDeliveryPolicy.decide(
            findings: [a, b, c], previouslyFiring: [:], overrides: [:], now: now)
        #expect(decision.notify.map(\.title) == ["Alpha", "Beta", "Zeta"])
    }

    @Test func severityMappingMatchesContract() {
        #expect(BackgroundAlertSeverityMapping.interruption(for: .info) == .passive)
        #expect(BackgroundAlertSeverityMapping.interruption(for: .warning) == .active)
        #expect(BackgroundAlertSeverityMapping.interruption(for: .critical) == .timeSensitive)
    }

    @Test func stateRoundTripsThroughJSON() throws {
        let serverID = UUID()
        let ruleID = UUID()
        var state = BackgroundAlertState()
        state.firing[serverID] = [
            "\(ruleID.uuidString)|CPU threshold": FiringAlert(
                ruleID: ruleID, title: "CPU threshold", severity: .critical)
        ]
        state.overrides[serverID] = [
            ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 600, now: now)
        ]
        state.lastRunAt = now

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(BackgroundAlertState.self, from: data)
        #expect(decoded == state)
    }
}

struct BackgroundHostFactsPolicyTests {

    private let cpuRule = HealthRule.threshold(
        id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true)
    private let memRule = HealthRule.threshold(
        id: UUID(), metric: .memory, warning: 85, critical: 95, enabled: true)
    private let diskRule = HealthRule.threshold(
        id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
    private let serviceRule = HealthRule.serviceFailed(
        id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true)
    private let portRule = HealthRule.portClosed(
        id: UUID(), port: 443, severity: .warning, enabled: true)

    // MARK: - Command composition

    @Test func noRulesYieldsNoCommand() throws {
        #expect(try BackgroundHostFactsPolicy.command(for: []) == nil)
        let disabled = HealthRule.threshold(
            id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: false)
        #expect(try BackgroundHostFactsPolicy.command(for: [disabled]) == nil)
    }

    @Test func commandIncludesOnlyNeededSections() throws {
        let command = try #require(try BackgroundHostFactsPolicy.command(for: [memRule]))
        #expect(command.contains("[MEM]"))
        #expect(!command.contains("[CPU1]"))
        #expect(!command.contains("[DISK]"))
        #expect(!command.contains("[FAILED]"))
        #expect(!command.contains("[PORTS]"))
        #expect(!command.contains("sleep 1"))
    }

    @Test func cpuSectionSamplesTwiceWithSleep() throws {
        let command = try #require(try BackgroundHostFactsPolicy.command(for: [cpuRule]))
        #expect(command.contains("[CPU1]"))
        #expect(command.contains("[CPU2]"))
        #expect(command.contains("sleep 1"))
    }

    @Test func httpURLsAreShellQuoted() throws {
        let rule = HealthRule.httpCheck(
            id: UUID(), name: "health", url: "https://127.0.0.1/x", severity: .critical, enabled: true)
        let command = try #require(try BackgroundHostFactsPolicy.command(for: [rule]))
        #expect(command.contains("'https://127.0.0.1/x'"))
    }

    @Test func hostileHTTPNameIsRejectedByQuoting() {
        let rule = HealthRule.httpCheck(
            id: UUID(), name: "x\u{0}y", url: "https://127.0.0.1/", severity: .critical, enabled: true)
        #expect(throws: Error.self) {
            _ = try BackgroundHostFactsPolicy.command(for: [rule])
        }
    }

    // MARK: - Parsing

    @Test func parsesCPUDeltaFromTwoSamples() {
        let raw = """
        [CPU1]
        cpu  100 0 100 700 100 0 0 0
        [CPU2]
        cpu  200 0 200 750 150 0 0 0
        """
        let facts = BackgroundHostFactsPolicy.parse(raw).facts
        // totals: 1000 → 1300 (Δ300); idle+iowait: 800 → 900 (Δ100) → 200/300 busy.
        let cpu = try? #require(facts.cpuUsage)
        #expect(cpu.map { abs($0 - 66.666) < 0.1 } == true)
    }

    @Test func zeroCPUDeltaYieldsNilNotCrash() {
        let raw = """
        [CPU1]
        cpu  100 0 100 700 100 0 0 0
        [CPU2]
        cpu  100 0 100 700 100 0 0 0
        """
        #expect(BackgroundHostFactsPolicy.parse(raw).facts.cpuUsage == nil)
    }

    @Test func parsesMemoryFromMeminfo() {
        let raw = """
        [MEM]
        MemTotal:       16384000 kB
        MemFree:         1000000 kB
        MemAvailable:    4096000 kB
        """
        let facts = BackgroundHostFactsPolicy.parse(raw).facts
        #expect(facts.memoryUsage == 75.0)
    }

    @Test func parsesDiskCapacityFromDF() {
        let raw = """
        [DISK]
        Filesystem     1-blocks       Used  Available Capacity Mounted on
        /dev/sda1    1000000000  370000000  630000000      37% /
        """
        #expect(BackgroundHostFactsPolicy.parse(raw).facts.diskUsage == 37.0)
    }

    @Test func parsesFailedServicesIncludingBulletPrefix() {
        let raw = """
        [FAILED]
        nginx.service loaded failed failed A high performance web server
        ● redis.service loaded failed failed Advanced key-value store
        [FAILED_END]
        """
        let (facts, coverage) = BackgroundHostFactsPolicy.parse(raw)
        #expect(facts.failedServices == ["nginx.service", "redis.service"])
        #expect(coverage.failedServicesEnumerated)
    }

    @Test func parsesPortsHTTPAndGPU() {
        let raw = """
        [PORTS]
        22
        443
        garbage
        [HTTP]
        health\tok
        api\tfail
        [GPU]
        42
        """
        let (facts, coverage) = BackgroundHostFactsPolicy.parse(raw)
        #expect(facts.openPorts == [22, 443])
        #expect(facts.httpResults == ["health": true, "api": false])
        #expect(facts.gpuUsage == 42)
        #expect(coverage.portsEnumerated)
    }

    @Test func portsUnavailableMarksCoverageFalseNotEmptyPorts() {
        let raw = """
        [PORTS]
        PORTS_UNAVAILABLE
        """
        let (facts, coverage) = BackgroundHostFactsPolicy.parse(raw)
        #expect(facts.openPorts.isEmpty)
        #expect(!coverage.portsEnumerated)
    }

    @Test func emptyPortsSectionIsTreatedAsNotEnumeratedAndSuppressesPortClosed() {
        // ss present but failing (e.g. rejects -H) prints nothing: unknown, not "all closed".
        let raw = """
        [PORTS]
        [HTTP]
        health\tok
        """
        let (facts, coverage) = BackgroundHostFactsPolicy.parse(raw)
        #expect(facts.openPorts.isEmpty)
        #expect(!coverage.portsEnumerated)
        let plan = BackgroundProbePlanner.plan(for: [portRule])
        let findings = BackgroundCheckEvaluator.findings(
            serverDisplayName: "web-01",
            rules: [portRule],
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: facts,
            onHostCoverage: coverage
        )
        #expect(findings.isEmpty)
    }

    @Test func httpUnavailableIsOmittedNotFalse() {
        let raw = """
        [HTTP]
        site\tunavailable
        other\tfail
        """
        let facts = BackgroundHostFactsPolicy.parse(raw).facts
        // 'unavailable' must NOT become a false (which would fire httpCheck).
        #expect(facts.httpResults["site"] == nil)
        #expect(facts.httpResults["other"] == false)
    }

    @Test func emptyOrGarbageOutputYieldsEmptyFacts() {
        let (facts, coverage) = BackgroundHostFactsPolicy.parse("complete nonsense\nwith lines\n")
        #expect(facts.cpuUsage == nil)
        #expect(facts.memoryUsage == nil)
        #expect(facts.diskUsage == nil)
        #expect(facts.failedServices.isEmpty)
        #expect(facts.openPorts.isEmpty)
        #expect(facts.httpResults.isEmpty)
        #expect(facts.gpuUsage == nil)
        #expect(!coverage.portsEnumerated)
        #expect(!coverage.failedServicesEnumerated)
    }

    // MARK: - End-to-end: command facts feed the engine correctly

    @Test func parsedFactsDriveEngineFindings() {
        let raw = """
        [MEM]
        MemTotal:       16384000 kB
        MemAvailable:    1000000 kB
        [FAILED]
        nginx.service loaded failed failed nginx
        """
        let facts = BackgroundHostFactsPolicy.parse(raw).facts
        let findings = HealthRuleEngine.evaluate(rules: [memRule, serviceRule, portRule, diskRule], facts: facts)
        // ~93.9% memory → warning; nginx failed → critical.
        // diskRule must NOT fire (no disk data) — but portRule WOULD fire on
        // empty openPorts, which is why the evaluator gates on-host rules on
        // facts presence as a whole; at this layer we assert the raw engine
        // behavior so that contract stays visible.
        #expect(findings.contains { $0.title.contains("MEMORY") && $0.severity == .warning })
        #expect(findings.contains { $0.title.contains("nginx.service") && $0.severity == .critical })
        #expect(!findings.contains { $0.title.contains("DISK") })
    }
}

/// A rule the cycle could not evaluate (locked device, unreachable SSH) must
/// keep its firing state and acknowledgement: missing facts are not a recovery.
struct UnevaluatedRuleStateTests {

    private let now = Date(timeIntervalSince1970: 1_750_000_000)
    private let cpuRule = HealthRule.threshold(
        id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true)

    private var priorFinding: HealthFinding {
        HealthFinding(ruleID: cpuRule.id, title: "CPU threshold", message: "msg", severity: .critical)
    }

    private func cycle(
        sshReachable: Bool,
        onHostFacts: HealthFacts?,
        ruleStillConfigured: Bool = true
    ) -> BackgroundAlertDecision {
        let rules = ruleStillConfigured ? [cpuRule] : []
        let plan = BackgroundProbePlanner.plan(for: rules)
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web-01",
            rules: rules,
            plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: sshReachable),
            onHostFacts: onHostFacts
        )
        return AlertDeliveryPolicy.decide(
            findings: evaluation.findings,
            previouslyFiring: [
                priorFinding.id: FiringAlert(
                    ruleID: cpuRule.id, title: priorFinding.title, severity: .critical)
            ],
            overrides: [cpuRule.id: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)],
            skippedRuleIDs: evaluation.skippedRuleIDs,
            configuredRuleIDs: Set(rules.map(\.id)).union([BackgroundReachabilityRule.ruleID]),
            now: now
        )
    }

    @Test func onHostRuleWithoutFactsIsNotRecoveredAndKeepsAcknowledgement() {
        let decision = cycle(sshReachable: true, onHostFacts: nil)
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[priorFinding.id]?.severity == .critical)
        #expect(decision.newOverrides[cpuRule.id]?.acknowledgedAt != nil)
    }

    @Test func onHostRuleWhileUnreachableIsNotRecoveredAndKeepsAcknowledgement() {
        let decision = cycle(sshReachable: false, onHostFacts: nil)
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[priorFinding.id]?.severity == .critical)
        #expect(decision.newOverrides[cpuRule.id]?.acknowledgedAt != nil)
        // The reachability alert itself still fires.
        #expect(decision.notify.map(\.ruleID) == [BackgroundReachabilityRule.ruleID])
    }

    @Test func evaluatedRuleThatClearedIsStillRecovered() {
        let decision = cycle(sshReachable: true, onHostFacts: HealthFacts(cpuUsage: 10))
        #expect(decision.recovered.keys.contains(priorFinding.id))
        #expect(decision.silentRecoveryIDs.isEmpty)
        #expect(decision.newFiring[priorFinding.id] == nil)
        #expect(decision.newOverrides[cpuRule.id] == nil)
    }

    @Test func snoozedSkippedRuleKeepsItsFiringState() {
        let rules = [cpuRule]
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web-01",
            rules: rules,
            plan: BackgroundProbePlanner.plan(for: rules),
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: nil
        )
        let decision = AlertDeliveryPolicy.decide(
            findings: evaluation.findings,
            previouslyFiring: [
                priorFinding.id: FiringAlert(
                    ruleID: cpuRule.id, title: priorFinding.title, severity: .critical)
            ],
            overrides: [cpuRule.id: AlertLocalOverrideState(snoozedUntil: now.addingTimeInterval(3600))],
            skippedRuleIDs: evaluation.skippedRuleIDs,
            now: now
        )
        #expect(decision.recovered.isEmpty)
        // Without the entry nothing would show later that the fault ended.
        #expect(decision.newFiring[priorFinding.id]?.severity == .critical)
    }

    /// Cycle for `cpuRule` that was firing (critical), with a snooze that ran out a
    /// minute ago and no cycle in between.
    private func lapsedSnoozeCycle(onHostFacts: HealthFacts?) -> BackgroundAlertDecision {
        let rules = [cpuRule]
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web-01",
            rules: rules,
            plan: BackgroundProbePlanner.plan(for: rules),
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: onHostFacts
        )
        return AlertDeliveryPolicy.decide(
            findings: evaluation.findings,
            previouslyFiring: [
                priorFinding.id: FiringAlert(
                    ruleID: cpuRule.id, title: priorFinding.title, severity: .critical)
            ],
            overrides: [cpuRule.id: AlertLocalOverrideState(snoozedUntil: now.addingTimeInterval(-60))],
            skippedRuleIDs: evaluation.skippedRuleIDs,
            now: now
        )
    }

    @Test func lapsedSnoozeSurvivesASkippedCycleAndKeepsTheFiringEntry() {
        let decision = lapsedSnoozeCycle(onHostFacts: nil)
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[priorFinding.id] != nil)
        #expect(decision.newOverrides[cpuRule.id]?.snoozedUntil != nil)
    }

    @Test func lapsedSnoozeRemindsOnceWhenTheRuleIsNextEvaluatedStillFiring() {
        let decision = lapsedSnoozeCycle(onHostFacts: HealthFacts(cpuUsage: 99))
        #expect(decision.notify.map(\.ruleID) == [cpuRule.id])
        #expect(decision.newFiring[priorFinding.id] != nil)
        #expect(decision.newOverrides[cpuRule.id] == nil)
    }

    @Test func lapsedSnoozeThenHealthyCycleStillReportsRecovery() {
        let decision = lapsedSnoozeCycle(onHostFacts: HealthFacts(cpuUsage: 10))
        #expect(decision.recovered.keys.contains(priorFinding.id))
        #expect(decision.notify.isEmpty)
        #expect(decision.newFiring[priorFinding.id] == nil)
        #expect(decision.newOverrides[cpuRule.id] == nil)
    }

    @Test func firingPortRuleIsNotRecoveredWhenPortListingIsEmpty() {
        // ss printed nothing (probe failed): the port rule is unavailable, not recovered.
        let portRule = HealthRule.portClosed(
            id: UUID(), port: 443, severity: .warning, enabled: true)
        let raw = "[PORTS]\n[HTTP]\nhealth\tok\n"
        let (facts, coverage) = BackgroundHostFactsPolicy.parse(raw)
        let rules = [portRule]
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web-01",
            rules: rules,
            plan: BackgroundProbePlanner.plan(for: rules),
            outcome: BackgroundProbeOutcome(sshReachable: true),
            onHostFacts: facts,
            onHostCoverage: coverage
        )
        let prior = HealthFinding(
            ruleID: portRule.id, title: "Port 443 closed", message: "msg", severity: .warning)
        let decision = AlertDeliveryPolicy.decide(
            findings: evaluation.findings,
            previouslyFiring: [
                prior.id: FiringAlert(ruleID: portRule.id, title: prior.title, severity: .warning)
            ],
            overrides: [portRule.id: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)],
            skippedRuleIDs: evaluation.skippedRuleIDs,
            now: now
        )
        #expect(evaluation.skippedRuleIDs == [portRule.id])
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[prior.id] != nil)
        #expect(decision.newOverrides[portRule.id]?.acknowledgedAt != nil)
    }

    @Test func removedRuleIsRecoveredEvenWithoutFacts() {
        // A deleted or disabled rule is not "skipped": its stale state clears, but without a note,
        // because nobody measured that the fault is gone.
        let decision = cycle(sshReachable: true, onHostFacts: nil, ruleStillConfigured: false)
        #expect(decision.recovered.keys.contains(priorFinding.id))
        #expect(decision.silentRecoveryIDs == [priorFinding.id])
        #expect(decision.newOverrides[cpuRule.id] == nil)
    }
}

/// F-069: the rules saved per server. Snoozes and firing alerts are keyed by rule ID, so a server whose rules
/// were never edited must still get the same IDs on every load.
struct HealthRuleStoreTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "nodex-health-rules-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func snoozeOnADefaultRuleHoldsAtTheNextLoad() throws {
        try withDefaults { defaults in
            let server = UUID()
            let now = Date(timeIntervalSince1970: 1_750_000_000)
            let facts = HealthFacts(cpuUsage: 99)
            let first = HealthRuleStore.load(for: server, defaults: defaults)
            let snoozed = try #require(HealthRuleEngine.evaluate(rules: first, facts: facts).first)

            let next = HealthRuleStore.load(for: server, defaults: defaults)
            #expect(next == first)
            let decision = AlertDeliveryPolicy.decide(
                findings: HealthRuleEngine.evaluate(rules: next, facts: facts),
                previouslyFiring: [:],
                overrides: [snoozed.ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)],
                now: now)
            #expect(decision.notify.isEmpty)
        }
    }

    @Test func removingAServerDropsOnlyItsRules() throws {
        try withDefaults { defaults in
            let deleted = UUID()
            let kept = UUID()
            let custom: [HealthRule] = [.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)]
            HealthRuleStore.save(custom, for: [deleted, kept], defaults: defaults)

            HealthRuleStore.remove(deleted, defaults: defaults)

            #expect(HealthRuleStore.load(for: kept, defaults: defaults) == custom)
            #expect(HealthRuleStore.load(for: deleted, defaults: defaults) != custom)
        }
    }

    @Test func rulesSavedBeforePerServerStorageAreStillUsed() throws {
        try withDefaults { defaults in
            let legacy: [HealthRule] = [.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)]
            defaults.set(try JSONEncoder().encode(legacy), forKey: "com.nodex.healthRules")
            // With the rule for failed services, which those versions did not have.
            let loaded = HealthRuleStore.load(for: UUID(), defaults: defaults)
            #expect(loaded.first == legacy.first)
            #expect(loaded.dropFirst().map(\.subject) == ["anyService"])
        }
    }

    /// The "HTTPS health" default of earlier versions fails on every healthy web server.
    @Test func retiredDefaultsAreDroppedFromSavedRules() throws {
        try withDefaults { defaults in
            let server = UUID()
            let retired = HealthRule.httpCheck(
                id: UUID(), name: "HTTPS health", url: "https://127.0.0.1/", severity: .critical, enabled: true)
            let own = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
            HealthRuleStore.save([retired, own], for: [server], defaults: defaults)
            #expect(HealthRuleStore.load(for: server, defaults: defaults) == [own])
        }
    }

    /// A rule from a later version, or a damaged one, belongs to its server: a change to another must not drop it.
    @Test func rulesThisVersionCannotDecodeSurviveAChangeToAnotherServer() throws {
        try withDefaults { defaults in
            let newer = UUID(), edited = UUID(), other = UUID()
            let custom: [HealthRule] = [.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)]
            HealthRuleStore.save(custom, for: [edited, other], defaults: defaults)
            let data = try #require(defaults.data(forKey: HealthRuleStore.key))
            var saved = try #require(try JSONSerialization.jsonObject(with: data) as? [Any])
            saved += [newer.uuidString, [["ruleOfALaterVersion": ["limit": 5]]]] as [Any]
            defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: HealthRuleStore.key)

            #expect(HealthRuleStore.load(for: other, defaults: defaults) == custom)
            HealthRuleStore.save(HealthRuleStore.load(for: newer, defaults: defaults), for: [edited], defaults: defaults)
            HealthRuleStore.remove(edited, defaults: defaults)

            #expect(HealthRuleStore.load(for: other, defaults: defaults) == custom)
            let kept = String(decoding: try #require(defaults.data(forKey: HealthRuleStore.key)), as: UTF8.self)
            #expect(kept.contains("ruleOfALaterVersion") && kept.contains(newer.uuidString))
            #expect(!kept.contains(edited.uuidString))
        }
    }

    /// Earlier versions wrote the same key with `JSONEncoder`, and may read it again after a downgrade.
    @Test func theFormatIsTheOneEarlierVersionsUse() throws {
        try withDefaults { defaults in
            let a = UUID(), b = UUID()
            let rules: [HealthRule] = [
                .threshold(id: UUID(), metric: .cpu, warning: 80.5, critical: 95, enabled: true),
                .portClosed(id: UUID(), port: 443, severity: .warning, enabled: false),
            ]
            defaults.set(try JSONEncoder().encode([a: rules]), forKey: HealthRuleStore.key)
            // Read once, the saved rules gain the default for failed services.
            let serviceDefault = HealthRulePackPolicy.pack(id: .baseline).rules.filter {
                if case .anyServiceFailed = $0 { true } else { false }
            }
            #expect(serviceDefault.count == 1)
            let upgraded = rules + serviceDefault
            #expect(HealthRuleStore.load(for: a, defaults: defaults) == upgraded)
            HealthRuleStore.save(rules, for: [b], defaults: defaults)
            let data = try #require(defaults.data(forKey: HealthRuleStore.key))
            #expect(try JSONDecoder().decode([UUID: [HealthRule]].self, from: data) == [a: upgraded, b: rules])
        }
    }

    /// A load never writes over rules it could not read.
    @Test func loadingNeverOverwritesRulesItCannotRead() throws {
        try withDefaults { defaults in
            let unreadable = Data("not rules".utf8)
            defaults.set(unreadable, forKey: HealthRuleStore.key)
            #expect(!HealthRuleStore.load(for: UUID(), defaults: defaults).isEmpty)
            #expect(defaults.data(forKey: HealthRuleStore.key) == unreadable)
        }
    }
}

/// F-065: rows deleted through the context leave the store's own list behind, so it must be loaded again; saving
/// it wrote every deleted server back.
struct ResetAppServerListTests {
    /// The real store against an on-disk container: rows deleted, list loaded again, then an add and a relaunch.
    @Test(.timeLimit(.minutes(5)))
    func deletedServersStayGoneAfterAnAddAndARelaunch() throws {
        let program = DemoModeDisableTests.prelude + DemoModeDisableTests.actions + #"""

            let storeURL = harnessDirectory.appendingPathComponent("Reset.store")

            @MainActor
            func server(_ name: String) -> HostConfig {
                HostConfig(
                    id: UUID(), displayName: name, hostname: "\(name).example", port: 22, username: "root",
                    pollIntervalSeconds: 5, alertLookbackMinutes: 60
                )
            }

            @MainActor
            func launch() throws -> (ServerPersistenceStore, ModelContext, ModelContainer) {
                let schema = Schema([
                    ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
                ])
                let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: storeURL)])
                let context = ModelContext(container)
                let store = makeStore(MemorySecureStore())
                store.setModelContext(context)
                store.load()
                return (store, context, container)
            }

            Task { @MainActor in
                do {
                    let (store, context, container) = try launch()
                    store.add(server("old"))
                    for record in try context.fetch(FetchDescriptor<ServerConfigRecord>()) { context.delete(record) }
                    try context.save()
                    store.load()
                    print("reset:listed=\(store.servers.count)")
                    store.add(server("new"))
                    let (relaunched, _, relaunchedContainer) = try launch()
                    let names = relaunched.servers.map { $0.displayName }.joined(separator: "+")
                    print("reset:relaunched=\(names)")
                    _ = (container, relaunchedContainer)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            dispatchMain()
            """#
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/ServerPersistenceStore.swift",
                "Nodex/Models/Stores/HostKeyTrustStore.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Stores/CredentialStore.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Models.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: program,
            linkNodexCore: true
        )
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines.contains("reset:listed=0"), "\(lines)")
        #expect(lines.contains("reset:relaunched=new"), "\(lines)")
    }
}

/// The app side of F-065, F-066 and F-069. AppViewModel and the SwiftUI screens cannot be compiled by the
/// harness, so these check the wiring in the source with comments and strings blanked.
struct ServerBoundStateWiringTests {
    private static let helpers = "Nodex/App/AppViewModel+Helpers.swift"
    private static let tools = "Nodex/UI/Screens/Settings/SettingsToolsSection.swift"

    private func code(_ start: String, in path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try ConnectionLifecycleRuntimeTests.declaration(start, in: path))
    }

    private func isOrdered(_ first: String, _ second: String, in text: String) throws -> Bool {
        let earlier = try #require(text.range(of: first), "missing \(first)")
        let later = try #require(text.range(of: second), "missing \(second)")
        return earlier.lowerBound < later.lowerBound
    }

    @Test func resetAppReloadsTheServerListAndNeverSavesTheOldOne() throws {
        let reset = try code("func resetAppData()", in: "Nodex/App/AppViewModel+Demo.swift")
        #expect(try isOrdered("serverStore.reset()", "servers = serverStore.servers", in: reset))
        #expect(!reset.contains("saveServers()"))
        // A database that was set aside holds servers and history too.
        #expect(reset.contains("DataContainer.deleteStoresSetAside()"))
        #expect(reset.contains("isResetIncomplete = !(rowsDeleted && historyDeleted && oldStoresDeleted)"))
    }

    /// A switch disconnects first, and that clears the previous server's Services error and lets the next
    /// server's distribution be read.
    @Test func switchingServersClearsTheServicesErrorAndTheDistroCheck() throws {
        let select = try code("func selectServer(", in: Self.helpers)
        #expect(try isOrdered("disconnect()", "selectedServerID = id", in: select))
        let disconnect = try code("func disconnect(", in: "Nodex/App/AppViewModel+Connection.swift")
        #expect(disconnect.contains("resetLiveData()"))
        let reset = try code("func resetLiveData()", in: Self.helpers)
        #expect(reset.contains("servicesError = nil"))
        #expect(reset.contains("distroDetectionAttempted = false"))
    }

    @Test func deletingAServerRemovesItsRulesChecksAndSearchesOnceTheRowIsGone() throws {
        let delete = try code("func deleteServer(", in: Self.helpers)
        #expect(try isOrdered("guard serverStore.delete(", "HealthRuleStore.remove(id)", in: delete))
        #expect(try isOrdered("guard serverStore.delete(", "ExportFolder.temporary.remove(serverID: id)", in: delete))
        #expect(try isOrdered("guard serverStore.delete(", "UptimeCheckStore.remove(id)", in: delete))
        #expect(try isOrdered("guard serverStore.delete(", "removeSavedLogSearches(of: id)", in: delete))
    }

    /// What an earlier version left behind goes only after the server list was read in full: a failed load, a
    /// pending migration or a store that was set aside may still name the server.
    @Test func leftoverSettingsGoOnlyWhenEveryServerIsKnown() throws {
        let cleanup = try code("func removeSettingsOfMissingServers()", in: Self.helpers)
        for check in ["!serversLoadFailed", "DataMigration.isComplete", "!DataContainer.hasStoreSetAside("] {
            #expect(try isOrdered(check, "HealthRuleStore.keepOnly(", in: cleanup), "\(check)")
        }
        #expect(try isOrdered("else { return }", "HealthRuleStore.keepOnly(", in: cleanup))
        let attach = try code("private static func attach(", in: "Nodex/App/NodexApp.swift")
        #expect(try isOrdered("viewModel.setModelContext(context)", "viewModel.removeSettingsOfMissingServers()", in: attach))
    }

    /// One server's tool output is cleared on a switch, and a result still on its way is dropped.
    @Test func toolResultsStayWithTheServerTheyWereReadFrom() throws {
        for (view, cleared) in [
            ("struct TmuxWorkspaceView: View", "outputAt = nil"),
            ("struct DiagnosticsToolView: View", "clearReport()"),
            ("struct MonitorToolView: View", "outputAt = nil"),
        ] {
            let source = try code(view, in: Self.tools)
            let change = try #require(source.range(of: ".onChange(of: settings.selectedServerID)"), "\(view)")
            #expect(source[change.upperBound...].prefix(600).contains(cleared), "\(view)")
        }
        let sameServer = "serverID == settings.selectedServerID else { return }"
        #expect(try code("private func resultForShownServer(", in: Self.tools)
            .contains("serverID == settings.selectedServerID else { return nil }"))
        #expect(try isOrdered(
            "await resultForShownServer", "output = text", in: code("private func capture(", in: Self.tools)))
        #expect(try isOrdered(sameServer, "report = output", in: code("private func generate()", in: Self.tools)))
    }

    /// Two saved searches tapped in a row: only the latest run may publish.
    @Test func onlyTheLatestMonitorRunShowsItsResult() throws {
        let run = try code("private func run() async", in: Self.tools)
        #expect(try isOrdered("requests.begin(serverID: settings.selectedServerID)", "switch kind", in: run))
        #expect(try isOrdered("guard requests.isCurrent(token)", "output = text", in: run))
        #expect(try isOrdered("guard requests.isCurrent(token)", "failure = message", in: run))
        #expect(run.contains("!Task.isCancelled"))
        let monitor = try code("struct MonitorToolView: View", in: Self.tools)
        #expect(monitor.contains(".onDisappear(perform: cancelRun)"))
        let start = try code("private func startRun()", in: Self.tools)
        #expect(try isOrdered("cancelRun()", "runTask = Task", in: start))
        let cancel = try code("private func cancelRun()", in: Self.tools)
        #expect(cancel.contains("runTask?.cancel()"))
    }
}
