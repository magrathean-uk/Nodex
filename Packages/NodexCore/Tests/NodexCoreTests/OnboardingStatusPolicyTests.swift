import XCTest

@testable import NodexCore

final class OnboardingStatusPolicyTests: XCTestCase {
    private func report(_ items: [OnboardingPreflightItem]) -> OnboardingPreflightReport {
        OnboardingPreflightReport(items: items)
    }

    func testProgressAndCancellationAreNeutral() {
        XCTAssertEqual(OnboardingStatusPolicy.checking().tone, .neutral)
        XCTAssertEqual(OnboardingStatusPolicy.cancelled().tone, .neutral)
    }

    func testOptionalFindingsAppearOnceAndDoNotMaskSuccess() {
        let optional = OnboardingPreflightItem(severity: .info, message: "Container status is unavailable.")
        let shown = OnboardingStatusPolicy.checked(connectedHeadline: "Connected", report: report([optional]))
        XCTAssertEqual(shown.tone, .success)
        XCTAssertEqual(shown.findings, [optional])
        XCTAssertFalse(shown.headline.contains(optional.message))
    }

    func testReadyReportIsNotRepeatedAsFinding() {
        let ready = OnboardingPreflightItem(severity: .ready, message: "Server checks look good for first sync.")
        let shown = OnboardingStatusPolicy.checked(connectedHeadline: "Connected", report: report([ready]))
        XCTAssertTrue(shown.findings.isEmpty)
        XCTAssertEqual(shown.tone, .success)
    }

    func testBlockingRequirementNamesRecovery() {
        let blocker = OnboardingPreflightItem(severity: .warning, message: "tmux workspace is on, but tmux could not start on this server.", blocksContinue: true)
        let other = OnboardingPreflightItem(severity: .info, message: "x")
        let shown = OnboardingStatusPolicy.checked(connectedHeadline: "Connected", report: report([blocker, other]))
        XCTAssertEqual(shown.tone, .error)
        XCTAssertEqual(shown.headline, blocker.message)
        XCTAssertEqual(shown.findings, [other])
        XCTAssertNotNil(shown.recovery)
    }

    func testDeferredSetupTitleAndDisabledReason() {
        XCTAssertEqual(OnboardingContinuationPolicy.primaryTitle(credential: .later, testPassed: false), "Save without connecting")
        XCTAssertEqual(OnboardingContinuationPolicy.primaryTitle(credential: .password(isEmpty: true), testPassed: false), "Test Connection")
        let reason = OnboardingContinuationPolicy.disabledReason(hasHost: true, hasUsername: false, credential: .password(isEmpty: true))
        XCTAssertEqual(reason, "Add a username and a password to continue, or choose Later to save without connecting.")
        XCTAssertNil(OnboardingContinuationPolicy.disabledReason(hasHost: true, hasUsername: true, credential: .later))
    }

    /// The hints of the host key prompt and the key picker name the group and the row as Settings shows them.
    func testSettingsHintsNameAnExistingGroup() {
        XCTAssertEqual(SettingsPlace.knownHosts, "Settings › Connection Management › Known Hosts")
        XCTAssertEqual(SettingsPlace.sshKeys, "Settings › Connection Management › SSH Keys")
    }

    func testChangedMessageLabelsEarlierAndPresentedValues() {
        let text = HostKeyConfirmationText.changedMessage(host: "a.example", port: 22, keyType: "ssh-ed25519", earlier: "SHA256:old", presented: "SHA256:new")
        XCTAssertTrue(text.contains("Earlier (trusted) fingerprint: SHA256:old"))
        XCTAssertTrue(text.contains("Presented now (ssh-ed25519): SHA256:new"))
    }
}
