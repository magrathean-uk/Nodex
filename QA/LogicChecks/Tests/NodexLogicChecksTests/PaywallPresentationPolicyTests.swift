import Testing
@testable import NodexLogicChecks

struct PaywallPresentationPolicyTests {
    @Test
    func smallPhonePrefersScrollableLayout() {
        #expect(
            PaywallPresentationPolicy.prefersScrollableLayout(
                availableHeight: 640,
                isAccessibilitySize: false
            )
        )
    }

    @Test
    func accessibilityTextPrefersScrollableLayout() {
        #expect(
            PaywallPresentationPolicy.prefersScrollableLayout(
                availableHeight: 900,
                isAccessibilitySize: true
            )
        )
    }

    @Test
    func compactPhoneUsesTightSpacing() {
        #expect(
            PaywallPresentationPolicy.usesTightSpacing(
                availableHeight: 820,
                isAccessibilitySize: false
            )
        )
    }

    @Test
    func accessGateHidesDemoAction() {
        #expect(
            !PaywallPresentationPolicy.showsDemoAction(
                hasDemoHandler: true,
                isAccessGate: true
            )
        )
    }

    @Test
    func nonGatedFlowCanShowDemoAction() {
        #expect(
            PaywallPresentationPolicy.showsDemoAction(
                hasDemoHandler: true,
                isAccessGate: false
            )
        )
    }

    @Test
    func narrowPhoneStacksSecondaryActions() {
        #expect(
            PaywallPresentationPolicy.stacksSecondaryActions(
                availableWidth: 393,
                isAccessibilitySize: false
            )
        )
    }

    @Test
    func widePhoneKeepsSecondaryActionsHorizontal() {
        #expect(
            !PaywallPresentationPolicy.stacksSecondaryActions(
                availableWidth: 430,
                isAccessibilitySize: false
            )
        )
    }

    @Test
    func compactPhoneContentColumnHonorsHorizontalInset() {
        #expect(
            PaywallPresentationPolicy.contentColumnWidth(
                availableWidth: 402,
                horizontalInset: 16,
                maxRegularWidth: nil
            ) == 370
        )
    }

    @Test
    func regularWidthContentColumnHonorsMaxWidth() {
        #expect(
            PaywallPresentationPolicy.contentColumnWidth(
                availableWidth: 900,
                horizontalInset: 18,
                maxRegularWidth: 560
            ) == 524
        )
    }

    @Test
    func compactPhoneUsesLeftNudge() {
        #expect(
            PaywallPresentationPolicy.compactHorizontalNudge(
                availableWidth: 402,
                isRegularWidth: false
            ) == -28
        )
    }

    @Test
    func regularWidthUsesNoHorizontalNudge() {
        #expect(
            PaywallPresentationPolicy.compactHorizontalNudge(
                availableWidth: 834,
                isRegularWidth: true
            ) == 0
        )
    }
}
