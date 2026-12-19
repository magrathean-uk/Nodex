import Foundation
import Testing

/// Wiring guards for #52 and #53. The wording and decisions are tested in NodexCore
/// (`OnboardingStatusPolicyTests`); these check the screens use them.
struct OnboardingHostKeyWiringTests {
    private func source(_ path: String) throws -> String {
        try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
    }

    @Test func onboardingSharesTheMainHostKeyPresentation() throws {
        let flow = try source("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        #expect(flow.contains(".hostKeyPromptPresentation()"))
        #expect(!flow.contains("KnownHostsStore.shared.remove"))
        let shared = try source("Nodex/UI/Navigation/HostKeyPromptPresentation.swift")
        #expect(shared.contains("Try Again"))
        #expect(shared.contains("HostKeyConfirmationText.changedMessage"))
    }

    @Test func statusAndContinuationUseThePolicies() throws {
        let flow = try source("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        #expect(flow.contains("OnboardingStatusPolicy.checked"))
        let step = try source("Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift")
        #expect(step.contains("OnboardingContinuationPolicy.primaryTitle"))
        #expect(step.contains("OnboardingContinuationPolicy.disabledReason"))
    }

    @Test func addServerSheetHasCancel() throws {
        let settings = try source("Nodex/UI/Screens/Settings/SettingsView.swift")
        #expect(settings.contains("onCancel: { showingOnboarding = false }"))
    }
}
