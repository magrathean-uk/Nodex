import Foundation
import Testing
@testable import NodexCore

/// F1b (D105, the #11 class): an on-host rule whose reading is absent must be
/// reported in skippedRuleIDs, never counted as evaluated with no finding.
@Suite(.shellRunDiagnostics)
struct BackgroundAlertingCoverageTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func evaluate(_ rules: [HealthRule], facts: HealthFacts) -> (findings: [HealthFinding], skippedRuleIDs: Set<UUID>) {
        BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: BackgroundProbePlanner.plan(for: rules),
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: facts,
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: true, failedServicesEnumerated: true)
        )
    }

    @Test func gpuRuleWithoutReadingIsSkipped() {
        let rule = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let result = evaluate([rule], facts: HealthFacts(gpuUsage: nil))
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs == [rule.id])
    }

    @Test func eachThresholdMetricWithoutReadingIsSkipped() {
        for metric in [HealthMetric.cpu, .memory, .disk] {
            let rule = HealthRule.threshold(id: UUID(), metric: metric, warning: 80, critical: 95, enabled: true)
            let result = evaluate([rule], facts: HealthFacts(gpuUsage: 10))
            #expect(result.findings.isEmpty, "\(metric)")
            #expect(result.skippedRuleIDs == [rule.id], "\(metric)")
        }
    }

    @Test func onHostHTTPRuleWithUnknownResultIsSkipped() {
        let rule = HealthRule.httpCheck(id: UUID(), name: "api", url: "http://localhost:8080", severity: .warning, enabled: true)
        let result = evaluate([rule], facts: HealthFacts(cpuUsage: 1))
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs == [rule.id])
    }

    @Test func presentReadingsAreEvaluatedNotSkipped() {
        let gpu = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let cpu = HealthRule.threshold(id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true)
        let http = HealthRule.httpCheck(id: UUID(), name: "api", url: "http://localhost:8080", severity: .warning, enabled: true)
        let service = HealthRule.serviceFailed(id: UUID(), serviceName: "nginx.service", severity: .warning, enabled: true)
        let facts = HealthFacts(cpuUsage: 96, failedServices: [], httpResults: ["api": true], gpuUsage: 40)
        let result = evaluate([gpu, cpu, http, service], facts: facts)
        #expect(result.skippedRuleIDs.isEmpty)
        #expect(result.findings.map(\.ruleID) == [cpu.id])
    }

    // MARK: - F1c: a failed service probe is not an evaluated one

    private let serviceRule = HealthRule.serviceFailed(
        id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true)

    private func evaluateParsed(_ raw: String, rules: [HealthRule]) -> (findings: [HealthFinding], skippedRuleIDs: Set<UUID>) {
        let parsed = BackgroundHostFactsPolicy.parse(raw)
        return BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: BackgroundProbePlanner.plan(for: rules),
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: parsed.facts,
            onHostCoverage: parsed.coverage
        )
    }

    /// Runs the real composite probe under /bin/sh with a stub `systemctl` first on PATH.
    private func runProbe(for rules: [HealthRule], systemctlStub: String) throws -> String {
        let fixture = try ShellFixture("f1c", standIns: ["systemctl": systemctlStub])
        defer { fixture.remove() }
        let command = try #require(try BackgroundHostFactsPolicy.command(for: rules))
        return try fixture.run(command, path: ["/usr/bin", "/bin"]).output
    }

    @Test func serviceRuleIsEvaluatedWhenSystemctlListedNothingSuccessfully() throws {
        let raw = try runProbe(for: [serviceRule], systemctlStub: "exit 0")
        let result = evaluateParsed(raw, rules: [serviceRule])
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs.isEmpty)
    }

    /// F1d (D112): a PTY would shorten a long unit name unless --full is passed; the stub does so.
    private static let longUnit = "very-long-application-worker-backend-sync-daemon@instance-1.service"
    private static let ellipsizingSystemctl = """
        case "$*" in
          *--full*) echo '\(longUnit) loaded failed failed Worker'; exit 0 ;;
          *) echo 'very-long-application-worker-backend-s…ance-1.service loaded failed failed Worker'; exit 0 ;;
        esac
        """

    @Test func failedUnitProbeAsksForFullNamesWithoutAPager() throws {
        let command = try #require(try BackgroundHostFactsPolicy.command(for: [serviceRule]))
        let line = try #require(command.split(separator: "\n").first { $0.contains("systemctl --failed") })
        #expect(line.contains("--full") && line.contains("--no-pager"), "\(line)")
    }

    @Test func longFailedUnitNameIsMatchedByItsExactRule() throws {
        let rule = HealthRule.serviceFailed(
            id: UUID(), serviceName: Self.longUnit, severity: .critical, enabled: true)
        let raw = try runProbe(for: [rule], systemctlStub: Self.ellipsizingSystemctl)
        let result = evaluateParsed(raw, rules: [rule])
        #expect(result.findings.map(\.ruleID) == [rule.id], "\(raw)")
        #expect(result.skippedRuleIDs.isEmpty)
    }

    @Test func serviceRuleIsSkippedWhenSystemctlFailsInTheRealProbe() throws {
        for stub in ["exit 1", "echo 'Failed to connect to bus' >&2; exit 1"] {
            let raw = try runProbe(for: [serviceRule], systemctlStub: stub)
            let result = evaluateParsed(raw, rules: [serviceRule])
            #expect(result.findings.isEmpty, "\(stub)")
            #expect(result.skippedRuleIDs == [serviceRule.id], "\(stub)")
        }
    }

    @Test func failedServiceProbeDoesNotMaskTheOtherRules() throws {
        let gpu = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let result = evaluateParsed("[FAILED]\n[GPU]\n95\n", rules: [serviceRule, gpu])
        #expect(result.skippedRuleIDs == [serviceRule.id])
        #expect(result.findings.map(\.ruleID) == [gpu.id])
    }
}
