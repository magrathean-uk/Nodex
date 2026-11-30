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
