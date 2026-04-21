import Testing
@testable import NodexLogicChecks

struct SubscriptionGatePolicyTests {
    @Test
    func inactiveValidServerDoesNotBlockStartup() {
        #expect(
            !SubscriptionGatePolicy.shouldShowPaywall(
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
    func unresolvedStatusDoesNotBlockStartup() {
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
    func demoModeDoesNotBlockStartup() {
        #expect(
            !SubscriptionGatePolicy.shouldShowPaywall(
                hasCompletedOnboarding: true,
                hasServers: true,
                isDemoMode: true,
                isDevUnlocked: false,
                didResolveInitialState: true,
                status: .inactive,
                selectedServerNeedsSetup: false
            )
        )
    }

    @Test
    func repairStateDoesNotBlockStartup() {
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
}
