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
    private let t = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func neverCheckedIsUnchecked() {
        #expect(AlertsCheckStatus().summary(active: 0, resolved: 0) == .unchecked)
    }

    @Test func checkingBeforeAnySuccessIsChecking() {
        var s = AlertsCheckStatus(); s.isChecking = true
        #expect(s.summary(active: 0, resolved: 0) == .checking)
    }

    @Test func failureBeforeAnySuccessNamesTheFailure() {
        var s = AlertsCheckStatus(); s.failure = "Timed out"
        #expect(s.summary(active: 0, resolved: 0) == .failed(message: "Timed out", lastChecked: nil))
    }

    @Test func successfulEmptyResultIsClearWithTimeAndWindow() {
        var s = AlertsCheckStatus(); s.lastSuccess = t; s.windowMinutes = 60
        #expect(s.summary(active: 0, resolved: 0) == .checked(at: t, windowMinutes: 60, active: 0, resolved: 0, isRefreshing: false))
    }

    @Test func failureAfterSuccessKeepsEarlierReadingAge() {
        var s = AlertsCheckStatus(); s.lastSuccess = t; s.windowMinutes = 60; s.failure = "Offline"
        #expect(s.summary(active: 2, resolved: 1) == .failed(message: "Offline", lastChecked: t))
    }

    @Test func refreshingKeepsEarlierReading() {
        var s = AlertsCheckStatus(); s.lastSuccess = t; s.windowMinutes = 30; s.isChecking = true
        #expect(s.summary(active: 1, resolved: 0) == .checked(at: t, windowMinutes: 30, active: 1, resolved: 0, isRefreshing: true))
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
