import Foundation
import Testing
@testable import NodexCore

/// One rule reports a finding for each failed unit. An acknowledgement belongs to the units it was given for.
struct AcknowledgedFindingsTests {
    private let rule = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func unit(_ name: String) -> HealthFinding {
        HealthFinding(ruleID: rule, title: "Service failed: \(name)", message: "m", severity: .critical)
    }

    private func decide(
        _ findings: [HealthFinding], firing: [HealthFinding], acknowledged: [HealthFinding]?, skipped: Set<UUID> = []
    ) -> BackgroundAlertDecision {
        AlertDeliveryPolicy.decide(
            findings: findings,
            previouslyFiring: Dictionary(uniqueKeysWithValues: firing.map {
                ($0.id, FiringAlert(ruleID: $0.ruleID, title: $0.title, severity: $0.severity))
            }),
            overrides: acknowledged.map {
                [rule: AlertLocalOverridePolicy.acknowledge(current: nil, findingIDs: $0.map(\.id), now: now)]
            } ?? [:],
            skippedRuleIDs: skipped, now: now)
    }

    @Test func anotherUnitIsNewsWhetherTheAcknowledgedOneStillFailsOrNot() {
        let a = unit("a"), b = unit("b")
        #expect(decide([a], firing: [a], acknowledged: [a]).notify.isEmpty)
        #expect(decide([a, b], firing: [a], acknowledged: [a]).notify == [b])
        // A recovered before a check saw B, so nothing of the rule is firing.
        #expect(decide([b], firing: [], acknowledged: [a]).notify == [b])
        #expect(decide([a, b], firing: [a, b], acknowledged: [a, b]).notify.isEmpty)
    }

    @Test func eachFindingLeavesTheAcknowledgementWhenItRecovers() {
        let a = unit("a"), b = unit("b")
        let one = decide([b], firing: [a, b], acknowledged: [a, b]).newOverrides[rule]
        #expect(one?.acknowledgedFindingIDs == [b.id])
        #expect(decide([a, b], firing: [b], acknowledged: [b]).notify == [a])
        #expect(decide([b], firing: [a, b], acknowledged: [a]).newOverrides[rule] == nil)
        // Without a reading nothing recovered.
        let unread = decide([], firing: [a], acknowledged: [a], skipped: [rule]).newOverrides[rule]
        #expect(unread?.acknowledgedFindingIDs == [a.id])
    }

    /// Stored by 2027.1.0, which did not note the findings.
    @Test func anOlderAcknowledgementKeepsItsMeaning() throws {
        let a = unit("a"), b = unit("b")
        let stored = try JSONDecoder().decode(
            AlertLocalOverrideState.self, from: Data(#"{"acknowledgedAt":800000000}"#.utf8))
        #expect(stored.acknowledgedAt == now && stored.acknowledgedFindingIDs == nil)
        let firing = [a.id: FiringAlert(ruleID: rule, title: a.title, severity: .critical)]
        #expect(AlertDeliveryPolicy.isCovered(a, byAcknowledgementIn: stored, firing: firing))
        #expect(!AlertDeliveryPolicy.isCovered(b, byAcknowledgementIn: stored, firing: firing))
        let next = AlertDeliveryPolicy.decide(
            findings: [a], previouslyFiring: firing, overrides: [rule: stored], now: now)
        #expect(next.notify.isEmpty && next.newOverrides[rule]?.acknowledgedAt == now)
        #expect(next.newOverrides[rule]?.acknowledgedFindingIDs == [a.id])
        // The app sees B in place of A first. That ends the acknowledgement, so the next check reports B.
        let seen = AlertDeliveryPolicy.decide(
            findings: [b], previouslyFiring: firing, overrides: [rule: stored], now: now)
        #expect(seen.newOverrides[rule] == nil)
        // Without a reading, or with nothing stored as firing, it stays as it is.
        let unread = AlertDeliveryPolicy.decide(
            findings: [], previouslyFiring: firing, overrides: [rule: stored], skippedRuleIDs: [rule], now: now)
        #expect(unread.newOverrides[rule] == stored)
        let unknown = AlertDeliveryPolicy.decide(findings: [a], previouslyFiring: [:], overrides: [rule: stored], now: now)
        #expect(unknown.notify.isEmpty && unknown.newOverrides[rule] == stored)
    }

    @Test func theFindingsOfAnAcknowledgementAreStored() throws {
        let state = AlertLocalOverridePolicy.acknowledge(current: nil, findingIDs: ["b", "a"], now: now)
        let restored = try JSONDecoder().decode(AlertLocalOverrideState.self, from: JSONEncoder().encode(state))
        #expect(restored == state && restored.acknowledgedFindingIDs == ["a", "b"])
        #expect(AlertLocalOverridePolicy.acknowledge(current: state, now: now).acknowledgedFindingIDs == nil)
    }
}
