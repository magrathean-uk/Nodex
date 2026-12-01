import Foundation
import Testing
@testable import NodexCore

/// F1b (D105, the #11 class): an on-host rule whose reading is absent must be
/// reported in skippedRuleIDs, never counted as evaluated with no finding.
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

    @Test func firingGpuAlertIsNotRecoveredWhenItsReadingGoesMissing() {
        let rule = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let firing = evaluate([rule], facts: HealthFacts(gpuUsage: 95))
        #expect(firing.findings.count == 1)
        let prior = firing.findings[0]
        let previous = [prior.id: FiringAlert(ruleID: rule.id, title: prior.title, severity: .critical)]

        let missing = evaluate([rule], facts: HealthFacts(gpuUsage: nil))
        let decision = AlertDeliveryPolicy.decide(
            findings: missing.findings, previouslyFiring: previous, overrides: [:],
            skippedRuleIDs: missing.skippedRuleIDs, now: now
        )
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[prior.id]?.severity == .critical)

        let healthy = evaluate([rule], facts: HealthFacts(gpuUsage: 10))
        let recovered = AlertDeliveryPolicy.decide(
            findings: healthy.findings, previouslyFiring: previous, overrides: [:],
            skippedRuleIDs: healthy.skippedRuleIDs, now: now
        )
        #expect(recovered.recovered[prior.id] != nil)
    }

    @Test func widgetRowIsPartialWhenTheGpuReadingIsMissing() {
        let rule = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let result = evaluate([rule], facts: HealthFacts(gpuUsage: nil))
        let row = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
            findings: result.findings, skippedRuleIDs: result.skippedRuleIDs
        )
        #expect(row.partial)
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
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-f1c-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("systemctl")
        try "#!/bin/sh\n\(systemctlStub)\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let command = try #require(try BackgroundHostFactsPolicy.command(for: rules))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["PATH": "\(dir.path):/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func serviceRuleIsSkippedWhenTheProbeSectionHasNoListingAndALaterSectionSucceeded() {
        // [FAILED] marker printed, systemctl produced nothing and no success
        // sentinel; [PORTS] after it parsed fine.
        let raw = "[FAILED]\n[PORTS]\n22\n"
        let result = evaluateParsed(raw, rules: [serviceRule])
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs == [serviceRule.id])
    }

    @Test func serviceRuleIsEvaluatedWhenSystemctlListedNothingSuccessfully() throws {
        let raw = try runProbe(for: [serviceRule], systemctlStub: "exit 0")
        let result = evaluateParsed(raw, rules: [serviceRule])
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs.isEmpty)
    }

    @Test func serviceRuleFiresWhenSystemctlListsTheFailedUnit() throws {
        let raw = try runProbe(
            for: [serviceRule],
            systemctlStub: "echo 'nginx.service loaded failed failed nginx'; exit 0")
        let result = evaluateParsed(raw, rules: [serviceRule])
        #expect(result.findings.map(\.ruleID) == [serviceRule.id])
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

    @Test func serviceRuleIsSkippedWhenSystemctlIsMissingInTheRealProbe() throws {
        // Command not found (127): only the marker is printed.
        let raw = try runProbe(for: [serviceRule], systemctlStub: "exit 127")
        let result = evaluateParsed(raw, rules: [serviceRule])
        #expect(result.skippedRuleIDs == [serviceRule.id])
    }

    @Test func failedServiceProbeDoesNotMaskTheOtherRules() throws {
        let gpu = HealthRule.gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        let result = evaluateParsed("[FAILED]\n[GPU]\n95\n", rules: [serviceRule, gpu])
        #expect(result.skippedRuleIDs == [serviceRule.id])
        #expect(result.findings.map(\.ruleID) == [gpu.id])
    }

    @Test func firingServiceAlertIsNotRecoveredWhenItsProbeFails() throws {
        let listed = try runProbe(
            for: [serviceRule], systemctlStub: "echo 'nginx.service loaded failed failed nginx'")
        let firing = evaluateParsed(listed, rules: [serviceRule])
        let prior = try #require(firing.findings.first)
        let previous = [prior.id: FiringAlert(ruleID: serviceRule.id, title: prior.title, severity: .critical)]

        let failed = evaluateParsed(try runProbe(for: [serviceRule], systemctlStub: "exit 1"), rules: [serviceRule])
        let decision = AlertDeliveryPolicy.decide(
            findings: failed.findings, previouslyFiring: previous, overrides: [:],
            skippedRuleIDs: failed.skippedRuleIDs, now: now
        )
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring[prior.id] != nil)
    }

    @Test func widgetRowIsPartialWhenTheServiceProbeFailed() throws {
        let result = evaluateParsed(try runProbe(for: [serviceRule], systemctlStub: "exit 1"), rules: [serviceRule])
        let row = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
            findings: result.findings, skippedRuleIDs: result.skippedRuleIDs
        )
        #expect(row.partial)
    }
}
