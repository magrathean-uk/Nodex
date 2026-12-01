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
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: true)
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
}
