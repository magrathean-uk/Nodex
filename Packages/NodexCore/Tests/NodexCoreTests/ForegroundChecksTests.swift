import Foundation
import Testing
@testable import NodexCore

struct ForegroundHealthEvaluatorTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let full = BackgroundFactCoverage(portsEnumerated: true, failedServicesEnumerated: true)

    private func port(_ p: Int) -> HealthRule { .portClosed(id: UUID(), port: p, severity: .critical, enabled: true) }

    @Test func notConnectedLeavesEveryEnabledRuleUnevaluatedWithNoFindings() {
        let rule = port(443)
        let disabled = HealthRule.portClosed(id: UUID(), port: 80, severity: .warning, enabled: false)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule, disabled], facts: nil, coverage: .none, unavailable: .notConnected, checkedAt: now)
        #expect(outcome.findings.isEmpty)
        #expect(outcome.unevaluated == [.init(ruleID: rule.id, reason: .notConnected)])
        #expect(!outcome.isComplete)
    }

    @Test func emptyPortSetWithoutEnumerationIsNotAClosedPort() {
        let rule = port(443)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: HealthFacts(), coverage: .none, unavailable: nil, checkedAt: now)
        #expect(outcome.findings.isEmpty)
        #expect(outcome.unevaluated.map(\.ruleID) == [rule.id])
    }

    @Test func mixedResultKeepsConfirmedFindingsBesideUnevaluatedChecks() {
        let cpu = HealthRule.threshold(id: UUID(), metric: .cpu, warning: 50, critical: 90, enabled: true)
        let gpu = HealthRule.gpuThreshold(id: UUID(), warning: 50, critical: 90, enabled: true)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [cpu, gpu], facts: HealthFacts(cpuUsage: 95), coverage: full, unavailable: nil, checkedAt: now)
        #expect(outcome.findings.map(\.ruleID) == [cpu.id])
        #expect(outcome.unevaluated == [.init(ruleID: gpu.id, reason: .noReading)])
        #expect(outcome.evaluatedRuleIDs == [cpu.id])
    }

    @Test func enumeratedPortsStillReportAClosedPort() {
        let rule = port(443)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: HealthFacts(openPorts: [22]), coverage: full, unavailable: nil, checkedAt: now)
        #expect(outcome.findings.map(\.ruleID) == [rule.id])
        #expect(outcome.isComplete)
    }

    @Test func completeCleanResultIsDatedAndCounted() {
        let rule = port(22)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: HealthFacts(openPorts: [22]), coverage: full, unavailable: nil, checkedAt: now)
        #expect(outcome.findings.isEmpty)
        #expect(outcome.isComplete)
        #expect(outcome.checkedAt == now)
        #expect(outcome.evaluatedRuleIDs == [rule.id])
    }

    @Test func failedServiceListingLeavesServiceRuleUnevaluated() {
        let rule = HealthRule.serviceFailed(id: UUID(), serviceName: "demo.service", severity: .warning, enabled: true)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: HealthFacts(), coverage: BackgroundFactCoverage(portsEnumerated: true),
            unavailable: nil, checkedAt: now)
        #expect(outcome.unevaluated.map(\.ruleID) == [rule.id])
    }

    @Test func noEnabledRulesIsNotAClearResult() {
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [], facts: HealthFacts(), coverage: full, unavailable: nil, checkedAt: now)
        #expect(outcome.evaluatedRuleIDs.isEmpty)
        #expect(!outcome.isComplete)
    }
}

struct AlertsCheckSummaryTests {
    private static let t = Date(timeIntervalSinceReferenceDate: 800_000_000)

    struct Reading: Sendable {
        let status: AlertsCheckStatus
        var active = 0
        var resolved = 0
        let expected: AlertsCheckStatus.Summary
    }

    @Test("alerts summary", arguments: [
        // Never checked.
        Reading(status: .init(), expected: .unchecked),
        // Checking before any success.
        Reading(status: .init(isChecking: true), expected: .checking),
        // A failure before any success names the failure.
        Reading(status: .init(failure: "Timed out"), expected: .failed(message: "Timed out", lastChecked: nil)),
        // A successful empty result is clear, with time and window.
        Reading(status: .init(lastSuccess: t, windowMinutes: 60),
                expected: .checked(at: t, windowMinutes: 60, active: 0, resolved: 0, isRefreshing: false)),
        // A failure after success keeps the age of the earlier reading.
        Reading(status: .init(lastSuccess: t, windowMinutes: 60, failure: "Offline"), active: 2, resolved: 1,
                expected: .failed(message: "Offline", lastChecked: t)),
        // Refreshing keeps the earlier reading.
        Reading(status: .init(lastSuccess: t, windowMinutes: 30, isChecking: true), active: 1,
                expected: .checked(at: t, windowMinutes: 30, active: 1, resolved: 0, isRefreshing: true)),
    ])
    func alertsSummary(_ reading: Reading) {
        #expect(reading.status.summary(active: reading.active, resolved: reading.resolved) == reading.expected)
    }

    @Test func seeAllAppearsOnlyBeyondTwenty() {
        #expect(!AlertsDisclosurePolicy.needsSeeAll(total: 20))
        #expect(AlertsDisclosurePolicy.needsSeeAll(total: 21))
    }

    @Test func countsSplitActiveFromResolved() {
        #expect(AlertsDisclosurePolicy.counts(resolvedFlags: [true, false, false, true, false]) == .init(active: 3, resolved: 2))
    }
}

struct PollOwnerSetTests {
    @Test func startsOnFirstOwnerAndStopsOnLast() {
        var owners = PollOwnerSet()
        let first = owners.add("overview")
        let second = owners.add("screen")
        let dropFirst = owners.remove("overview")
        let dropLast = owners.remove("screen")
        let dropAgain = owners.remove("screen")
        #expect(first)
        #expect(!second)
        #expect(!dropFirst)
        #expect(dropLast)
        #expect(!dropAgain)
    }
}
