import XCTest

@testable import NodexCore

final class MonitoringContextPolicyTests: XCTestCase {
    func testConnectedButLateReadingsAreNotLive() {
        let delayed = MonitoringContextPolicy.statusText(
            kind: .connected, lastUpdatedAge: 12, expectedInterval: 5, retryRemaining: nil)
        XCTAssertEqual(delayed.title, "Delayed")
        let stale = MonitoringContextPolicy.statusText(
            kind: .connected, lastUpdatedAge: 120, expectedInterval: 5, retryRemaining: nil)
        XCTAssertEqual(stale.title, "Stale")
        XCTAssertTrue(stale.detail.contains("2m ago"))
    }

    func testWaitingOfflineAndReconnectingAreDistinct() {
        func text(_ kind: MonitoringConnectionKind, _ age: TimeInterval?) -> MonitoringStatusText {
            MonitoringContextPolicy.statusText(kind: kind, lastUpdatedAge: age, expectedInterval: 5, retryRemaining: 7.2)
        }
        XCTAssertEqual(text(.connected, nil).title, "Waiting")
        XCTAssertEqual(text(.offline, 300).detail, "Showing saved readings from 5m ago.")
        XCTAssertEqual(text(.reconnecting, 300).detail, "Retrying in 8s. Last reading 5m ago.")
        XCTAssertEqual(text(.offline, nil).detail, "Not connected to the selected server.")
    }

    /// A long line is cut at its end, so the state and the age stand before the name.
    func testSubtitlePutsStateAndAgeBeforeTheServer() {
        XCTAssertEqual(
            MonitoringContextPolicy.subtitle(
                serverName: "alpha", kind: .connected, lastUpdatedAge: 3, expectedInterval: 5),
            "Live · 3s ago · alpha")
        XCTAssertEqual(
            MonitoringContextPolicy.subtitle(
                serverName: "alpha", kind: .offline, lastUpdatedAge: 90, expectedInterval: 5),
            "Offline · last reading 1m ago · alpha")
        XCTAssertEqual(
            MonitoringContextPolicy.subtitle(
                serverName: nil, kind: .connected, lastUpdatedAge: 0.2, expectedInterval: 5),
            "Live · just now")
    }

    func testNothingIsAwaitedWithoutAConnection() {
        for kind in [MonitoringConnectionKind.connected, .connecting, .reconnecting] {
            XCTAssertEqual(MonitoringContextPolicy.pendingReadingText(kind: kind), "Waiting")
        }
        for kind in [MonitoringConnectionKind.offline, .failed(message: "refused")] {
            XCTAssertEqual(MonitoringContextPolicy.pendingReadingText(kind: kind), "Not read yet")
            XCTAssertFalse(MonitoringContextPolicy.awaitsReadings(kind))
        }
    }

    func testRetryCountdownFollowsTheDeadline() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(MonitoringContextPolicy.retryRemaining(deadline: now.addingTimeInterval(9), now: now), 9)
        XCTAssertEqual(MonitoringContextPolicy.retryRemaining(deadline: now.addingTimeInterval(-3), now: now), 0)
        XCTAssertNil(MonitoringContextPolicy.retryRemaining(deadline: nil, now: now))
    }

    func testChooserSeparatesDuplicateNames() {
        let others = [(name: "web", hostname: "a.example.test", username: "ops", port: 22)]
        XCTAssertEqual(
            MonitoringContextPolicy.chooserTitle(
                name: "web", hostname: "b.example.test", username: "ops", port: 22, others: others),
            "web (b.example.test)")
        XCTAssertEqual(
            MonitoringContextPolicy.chooserTitle(
                name: "web", hostname: "a.example.test", username: "dev", port: 2222, others: others),
            "web (dev@a.example.test:2222)")
        XCTAssertEqual(
            MonitoringContextPolicy.chooserTitle(name: "db", hostname: "c.example.test", username: "x", port: 22, others: others),
            "db")
    }

    func testFirstReadingRevealsWithoutDelayAndOldOnesDoNot() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(InitialSyncPolicy.shouldReveal(firstReadingAt: start.addingTimeInterval(0.4), attemptStart: start))
        XCTAssertFalse(InitialSyncPolicy.shouldReveal(firstReadingAt: start.addingTimeInterval(-1), attemptStart: start))
        XCTAssertFalse(InitialSyncPolicy.shouldReveal(firstReadingAt: nil, attemptStart: start))
    }

    func testStallOffersEscapeWithoutASample() {
        XCTAssertTrue(InitialSyncPolicy.offersEscape(hasStalled: true, hasFailed: false))
        XCTAssertTrue(InitialSyncPolicy.offersEscape(hasStalled: false, hasFailed: true))
        XCTAssertFalse(InitialSyncPolicy.offersEscape(hasStalled: false, hasFailed: false))
    }

    func testOptionalStepsAreTickedOnlyBySuccess() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(InitialSyncPolicy.optionalStep(succeededAt: nil, failed: false, attemptStart: start), .pending)
        XCTAssertEqual(InitialSyncPolicy.optionalStep(succeededAt: nil, failed: true, attemptStart: start), .failed)
        XCTAssertEqual(
            InitialSyncPolicy.optionalStep(succeededAt: start.addingTimeInterval(-5), failed: false, attemptStart: start), .pending)
        XCTAssertEqual(
            InitialSyncPolicy.optionalStep(succeededAt: start.addingTimeInterval(2), failed: false, attemptStart: start), .done)
        // The latest check failed: an earlier success does not tick the step.
        XCTAssertEqual(
            InitialSyncPolicy.optionalStep(succeededAt: start.addingTimeInterval(2), failed: true, attemptStart: start), .failed)
        let progress = InitialSyncPolicy.progress([.done, .failed, .pending])
        XCTAssertEqual(progress.done, 1)
        XCTAssertEqual(progress.total, 3)
    }

    func testRefreshFeedbackSeparatesSuccessFromSkippedAndFailed() {
        XCTAssertEqual(RefreshFeedback.combined([.succeeded, .skipped]), .succeeded)
        XCTAssertEqual(RefreshFeedback.combined([.succeeded, .failed]), .failed)
        XCTAssertEqual(RefreshFeedback.combined([.skipped]), .skipped)
        XCTAssertEqual(RefreshFeedback.combined([]), .skipped)
    }
}
