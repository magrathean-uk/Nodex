import Testing
@testable import NodexLogicChecks

struct PremiumFeatureAccessPolicyTests {
    @Test
    func inactiveSubscriptionKeepsPremiumLocked() {
        #expect(
            !PremiumFeatureAccessPolicy.isUnlocked(
                .dockerOverview,
                status: .inactive,
                isDemoMode: false,
                isDevUnlocked: false
            )
        )
    }

    @Test
    func trialUnlocksPremiumFeatures() {
        #expect(
            PremiumFeatureAccessPolicy.isUnlocked(
                .serviceActions,
                status: .trial,
                isDemoMode: false,
                isDevUnlocked: false
            )
        )
    }

    @Test
    func demoModeBypassesPremiumLocks() {
        #expect(
            PremiumFeatureAccessPolicy.isUnlocked(
                .historyExport,
                status: .inactive,
                isDemoMode: true,
                isDevUnlocked: false
            )
        )
    }

    @Test
    func devUnlockBypassesPremiumLocks() {
        #expect(
            PremiumFeatureAccessPolicy.isUnlocked(
                .dockerActions,
                status: .unknown,
                isDemoMode: false,
                isDevUnlocked: true
            )
        )
    }

    @Test
    func inactiveFeatureReturnsPaywallAction() {
        let result = PremiumGatePolicy.evaluate(
            .dockerOverview,
            status: .inactive,
            isDemoMode: false,
            isDevUnlocked: false
        )

        #expect(!result.isUnlocked)
        #expect(result.paywallAction == .presentPaywall(feature: .dockerOverview))
    }

    @Test
    func activeFeatureReturnsNoPaywallAction() {
        let result = PremiumGatePolicy.evaluate(
            .serviceActions,
            status: .active,
            isDemoMode: false,
            isDevUnlocked: false
        )

        #expect(result.isUnlocked)
        #expect(result.paywallAction == nil)
    }
}
