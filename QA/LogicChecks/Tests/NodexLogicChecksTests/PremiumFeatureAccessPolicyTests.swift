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
}
