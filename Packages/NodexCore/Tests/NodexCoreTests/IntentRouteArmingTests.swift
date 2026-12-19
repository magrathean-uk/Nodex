import Foundation
import Testing

@testable import NodexCore

struct IntentRouteArmingTests {
    private let a = UUID()
    private let b = UUID()

    @Test
    func armsForTheSelectedServerOnlyAfterTheSwitchHappened() {
        // No target named: the current server. Target already selected: it. Switch not done yet: nothing.
        #expect(IntentRouteArming.armedServerID(requested: nil, selected: a) == a)
        #expect(IntentRouteArming.armedServerID(requested: b, selected: b) == b)
        #expect(IntentRouteArming.armedServerID(requested: b, selected: a) == nil)
        #expect(IntentRouteArming.armedServerID(requested: nil, selected: nil) == nil)
        #expect(IntentRouteArming.armedServerID(requested: b, selected: nil) == nil)
    }

    @Test
    func aRouteForAnotherServerIsNotCurrent() {
        #expect(IntentRouteArming.isCurrent(routeServerID: a, selected: a))
        #expect(!IntentRouteArming.isCurrent(routeServerID: a, selected: b))
        #expect(!IntentRouteArming.isCurrent(routeServerID: a, selected: nil))
    }
}

struct IntentRouteOutcomeTests {
    private let a = UUID()
    private let b = UUID()

    @Test
    func aDeletedTargetNeverFallsBackToTheSelectedServer() {
        #expect(IntentRouteOutcome.resolve(requested: b, selected: a, available: [a]) == .serverUnavailable)
        #expect(IntentRouteOutcome.resolve(requested: b, selected: b, available: [a]) == .serverUnavailable)
    }

    @Test
    func anUnswitchedTargetArmsNothing() {
        #expect(IntentRouteOutcome.resolve(requested: b, selected: a, available: [a, b]) == .notSwitched)
        #expect(IntentRouteOutcome.resolve(requested: b, selected: a, available: [a, b]).userMessage != nil)
    }

    @Test
    func aSwitchedOrUnnamedTargetArms() {
        #expect(IntentRouteOutcome.resolve(requested: b, selected: b, available: [a, b]) == .armed(b))
        #expect(IntentRouteOutcome.resolve(requested: nil, selected: a, available: [a]) == .armed(a))
        #expect(IntentRouteOutcome.resolve(requested: nil, selected: a, available: [a]).userMessage == nil)
    }
}

struct AlertOpenOutcomeTests {
    @Test
    func namesTheServerAndFindingWhenStillFiring() {
        let outcome = AlertOpenOutcome.resolve(serverName: "lab-1", firingTitle: "Disk almost full")
        #expect(outcome == .finding(serverName: "lab-1", title: "Disk almost full"))
        #expect(outcome.message.contains("Disk almost full"))
    }

    @Test
    func aClearedFindingIsExplainedAndDistinctFromAnActiveOne() {
        let cleared = AlertOpenOutcome.resolve(serverName: "lab-1", firingTitle: nil)
        #expect(cleared == .noLongerFiring(serverName: "lab-1"))
        #expect(cleared.message.contains("no longer active"))
        #expect(cleared.message != AlertOpenOutcome.resolve(serverName: "lab-1", firingTitle: "x").message)
    }

    @Test
    func aDeletedServerIsExplained() {
        #expect(AlertOpenOutcome.resolve(serverName: nil, firingTitle: "x") == .serverUnavailable)
    }
}
