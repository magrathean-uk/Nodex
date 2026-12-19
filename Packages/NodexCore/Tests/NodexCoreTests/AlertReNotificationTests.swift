import Foundation
import Testing
@testable import NodexCore

/// #26 item 13: hysteresis and cooldown so an oscillating metric does not notify each time.
struct AlertReNotificationTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let rule = UUID()

    private func finding(_ severity: HealthRuleSeverity) -> HealthFinding {
        HealthFinding(ruleID: rule, title: "CPU threshold", message: "m", severity: severity)
    }

    private struct Run {
        var firing: [String: FiringAlert] = [:]
        var memory: [String: RecoveredAlertMemory] = [:]
        var notified: [HealthRuleSeverity] = []
        var recoveries = 0
        var announcedRecoveries = 0
    }

    private func step(_ run: inout Run, _ severity: HealthRuleSeverity?, at offset: TimeInterval) {
        let decision = AlertDeliveryPolicy.decide(
            findings: severity.map { [finding($0)] } ?? [], previouslyFiring: run.firing, overrides: [:],
            recentlyRecovered: run.memory, now: t0.addingTimeInterval(offset))
        run.notified += decision.notify.map(\.severity)
        run.recoveries += decision.recovered.count
        run.announcedRecoveries += decision.recovered.keys.filter { !decision.silentRecoveryIDs.contains($0) }.count
        run.firing = decision.newFiring
        run.memory = decision.newRecentlyRecovered
    }

    @Test func firstBreachStillNotifiesImmediately() {
        var run = Run()
        step(&run, .warning, at: 0)
        #expect(run.notified == [.warning])
    }

    @Test func quickReBreachAfterRecoveryDoesNotNotifyAgain() {
        var run = Run()
        step(&run, .warning, at: 0)
        step(&run, nil, at: 60)
        step(&run, .warning, at: 120)
        #expect(run.notified == [.warning])
        #expect(run.recoveries == 1)
        #expect(run.firing.count == 1)
    }

    @Test func reBreachAfterCooldownNotifiesAgain() {
        var run = Run()
        step(&run, .warning, at: 0)
        step(&run, nil, at: 60)
        step(&run, .warning, at: 60 + AlertReNotificationPolicy.cooldown + 1)
        #expect(run.notified == [.warning, .warning])
    }

    @Test func oscillationNotifiesOncePerCooldown() {
        var run = Run()
        for i in 0..<6 {
            step(&run, .warning, at: Double(i) * 240)
            step(&run, nil, at: Double(i) * 240 + 120)
        }
        #expect(run.notified == [.warning, .warning])
    }

    @Test func criticalWarningCriticalWithinCooldownPostsOneCritical() {
        var run = Run()
        step(&run, .critical, at: 0)
        step(&run, .warning, at: 60)
        step(&run, .critical, at: 120)
        #expect(run.notified == [.critical])
    }

    @Test func criticalWarningCriticalAfterCooldownNotifiesAgain() {
        var run = Run()
        step(&run, .critical, at: 0)
        step(&run, .warning, at: 60)
        step(&run, .critical, at: AlertReNotificationPolicy.cooldown + 120)
        #expect(run.notified == [.critical, .critical])
    }

    @Test func higherSeverityThanNotifiedStillNotifiesAtOnce() {
        var run = Run()
        step(&run, .warning, at: 0)
        step(&run, nil, at: 60)
        step(&run, .critical, at: 120)
        #expect(run.notified == [.warning, .critical])
    }

    @Test func storedStateWithoutNewFieldsDecodes() throws {
        let server = UUID(), rule = UUID()
        let alert = #"{"ruleID":"\#(rule.uuidString)","title":"CPU","severity":"warning"}"#
        let decoded = try JSONDecoder().decode(FiringAlert.self, from: Data(alert.utf8))
        #expect(decoded.notifiedSeverity == nil && decoded.lastNotifiedAt == nil)
        let state = try JSONDecoder().decode(BackgroundAlertState.self, from: Data(#"{"firing":[],"overrides":[]}"#.utf8))
        #expect(state.recentlyRecovered.isEmpty && state.firing.isEmpty)
        // Round trip keeps the new field.
        var next = BackgroundAlertState()
        next.recentlyRecovered[server] = ["k": RecoveredAlertMemory(
            notifiedSeverity: .critical, lastNotifiedAt: t0, recoveredAt: t0)]
        let back = try JSONDecoder().decode(BackgroundAlertState.self, from: JSONEncoder().encode(next))
        #expect(back == next)
    }

    @Test func oldFiringEntryWithoutNotifyTimeStillEscalates() {
        let f = finding(.critical)
        let prior = [f.id: FiringAlert(ruleID: rule, title: f.title, severity: .warning)]
        let decision = AlertDeliveryPolicy.decide(findings: [f], previouslyFiring: prior, overrides: [:], now: t0)
        #expect(decision.notify == [f])
    }

    // MARK: Hysteresis in the engine

    @Test func firingThresholdRuleHoldsUntilMarginIsCleared() {
        let rules = [HealthRule.threshold(id: rule, metric: .cpu, warning: 80, critical: 95, enabled: true)]
        func severity(_ cpu: Double, held: HealthRuleSeverity?) -> HealthRuleSeverity? {
            HealthRuleEngine.evaluate(
                rules: rules, facts: HealthFacts(cpuUsage: cpu), firing: held.map { [rule: $0] } ?? [:]
            ).first?.severity
        }
        #expect(severity(79, held: nil) == nil)
        #expect(severity(79, held: .warning) == .warning)     // within 5% below 80 (76)
        #expect(severity(75, held: .warning) == nil)
        #expect(severity(94, held: .critical) == .critical)   // within 5% below 95 (90.25)
        #expect(severity(94, held: .warning) == .warning)
        #expect(severity(88, held: .critical) == .warning)
    }

    /// A rule flapping every few minutes announces one breach and one recovery per cooldown, not a
    /// stream of recoveries, and is not suppressed forever.
    @Test func flappingAnnouncesAtMostOncePerCooldown() {
        var run = Run()
        // 0..<1800 s, breach every 240 s and recovery 120 s later: three cooldown windows.
        for i in 0..<8 {
            step(&run, .warning, at: Double(i) * 240)
            step(&run, nil, at: Double(i) * 240 + 120)
        }
        #expect(run.notified.count >= 2 && run.notified.count <= 3, "\(run.notified)")
        #expect(run.announcedRecoveries == run.notified.count, "\(run.announcedRecoveries)")
    }
}
