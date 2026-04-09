import Testing
@testable import NodexLogicChecks

struct SubscriptionGatePolicyTests {
    @Test
    func inactiveValidServerShowsPaywall() {
        #expect(
            SubscriptionGatePolicy.shouldShowPaywall(
                hasCompletedOnboarding: true,
                hasServers: true,
                isDemoMode: false,
                isDevUnlocked: false,
                didResolveInitialState: true,
                status: .inactive,
                selectedServerNeedsSetup: false
            )
        )
    }

    @Test
    func inactiveServerNeedingSetupSkipsPaywallForRepair() {
        #expect(
            !SubscriptionGatePolicy.shouldShowPaywall(
                hasCompletedOnboarding: true,
                hasServers: true,
                isDemoMode: false,
                isDevUnlocked: false,
                didResolveInitialState: true,
                status: .inactive,
                selectedServerNeedsSetup: true
            )
        )
    }

    @Test
    func unresolvedStatusNeverShowsPaywall() {
        #expect(
            !SubscriptionGatePolicy.shouldShowPaywall(
                hasCompletedOnboarding: true,
                hasServers: true,
                isDemoMode: false,
                isDevUnlocked: false,
                didResolveInitialState: false,
                status: .inactive,
                selectedServerNeedsSetup: false
            )
        )
    }

    @Test
    func activeSubscriptionSkipsPaywall() {
        #expect(
            !SubscriptionGatePolicy.shouldShowPaywall(
                hasCompletedOnboarding: true,
                hasServers: true,
                isDemoMode: false,
                isDevUnlocked: false,
                didResolveInitialState: true,
                status: .active,
                selectedServerNeedsSetup: false
            )
        )
    }
}
