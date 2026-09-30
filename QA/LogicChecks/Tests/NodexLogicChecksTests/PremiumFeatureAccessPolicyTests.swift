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
        for feature in PremiumFeature.allCasesForTest {
            #expect(
                PremiumFeatureAccessPolicy.isUnlocked(
                    feature,
                    status: .trial,
                    isDemoMode: false,
                    isDevUnlocked: false
                )
            )
        }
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

    /// Defensive default: when entitlement state hasn't loaded yet
    /// (`.unknown`), premium features must stay LOCKED. The common
    /// failure mode would be "default-open while we're loading," which
    /// would briefly grant premium access on every cold launch.
    @Test
    func unknownSubscriptionKeepsPremiumLockedAsDefensiveDefault() {
        for feature in PremiumFeature.allCasesForTest {
            #expect(
                !PremiumFeatureAccessPolicy.isUnlocked(
                    feature,
                    status: .unknown,
                    isDemoMode: false,
                    isDevUnlocked: false
                ),
                "feature=\(feature) — unknown status must default to LOCKED"
            )
        }
    }

    /// Active status unlocks all premium features (the obvious happy
    /// path; explicit so a regression that ties unlock to a specific
    /// feature would fail).
    @Test
    func activeSubscriptionUnlocksEveryPremiumFeature() {
        for feature in PremiumFeature.allCasesForTest {
            #expect(
                PremiumFeatureAccessPolicy.isUnlocked(
                    feature,
                    status: .active,
                    isDemoMode: false,
                    isDevUnlocked: false
                ),
                "feature=\(feature) — active subscription must unlock"
            )
        }
    }

    /// `evaluate` preserves the input feature on the result, even when
    /// returning a paywall action. UI binds the action to a sheet keyed
    /// by feature; if the result feature ever drifted, the wrong sheet
    /// would show.
    @Test
    func evaluateResultPreservesFeatureIdentity() {
        for feature in PremiumFeature.allCasesForTest {
            // Locked path
            let locked = PremiumGatePolicy.evaluate(
                feature,
                status: .inactive,
                isDemoMode: false,
                isDevUnlocked: false
            )
            #expect(locked.feature == feature)
            #expect(locked.paywallAction == .presentPaywall(feature: feature))
            // Unlocked path
            let unlocked = PremiumGatePolicy.evaluate(
                feature,
                status: .active,
                isDemoMode: false,
                isDevUnlocked: false
            )
            #expect(unlocked.feature == feature)
            #expect(unlocked.paywallAction == nil)
        }
    }

    /// Both bypass flags true is a possible combination (TestFlight
    /// build with demo mode also engaged). Confirm the OR semantics
    /// hold — either flag alone suffices, both together still
    /// unlocks.
    @Test
    func bothBypassFlagsTrueStillUnlocks() {
        for feature in PremiumFeature.allCasesForTest {
            #expect(
                PremiumFeatureAccessPolicy.isUnlocked(
                    feature,
                    status: .inactive,
                    isDemoMode: true,
                    isDevUnlocked: true
                )
            )
        }
    }
}

/// Small helper to enumerate features in tests without exposing
/// `CaseIterable` on the public type (which would tie the API to all
/// future feature additions). Kept private to this test file.
extension PremiumFeature {
    fileprivate static var allCasesForTest: [PremiumFeature] {
        [.dockerOverview, .dockerActions, .serviceActions, .historyExport]
    }
}
