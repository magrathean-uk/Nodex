import Testing
@testable import NodexLogicChecks

struct PollingLifecyclePolicyTests {
    @Test
    func missingTimestampIsUnavailable() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: nil, expectedInterval: 5) == .unavailable)
    }

    @Test
    func recentUpdateIsLive() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 4, expectedInterval: 5) == .live)
    }

    @Test
    func moderatelyLateUpdateIsDelayed() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 10, expectedInterval: 5) == .delayed)
    }

    @Test
    func veryLateUpdateIsStale() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 20, expectedInterval: 5) == .stale)
    }
}
