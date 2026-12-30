import Foundation
import Testing

/// Wiring guards for #52 and #53. The wording and decisions are tested in NodexCore
/// (`OnboardingStatusPolicyTests`); these check the screens use them.
struct OnboardingHostKeyWiringTests {
    private func source(_ path: String) throws -> String {
        try SourceHarness.text(path)
    }

    @Test func onboardingSharesTheMainHostKeyPresentation() throws {
        let flow = try source("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        #expect(flow.contains(".hostKeyPromptPresentation()"))
        #expect(!flow.contains("KnownHostsStore.shared.remove"))
        let shared = try source("Nodex/UI/Navigation/HostKeyPromptPresentation.swift")
        #expect(shared.contains("Try Again"))
        #expect(shared.contains("HostKeyConfirmationText.changedMessage"))
    }
}
