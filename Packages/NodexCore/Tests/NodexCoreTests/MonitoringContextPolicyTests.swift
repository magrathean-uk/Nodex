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

    func testSubtitleNamesServerAndAge() {
        XCTAssertEqual(
            MonitoringContextPolicy.subtitle(
                serverName: "alpha", kind: .connected, lastUpdatedAge: 3, expectedInterval: 5),
            "alpha · Live · updated 3s ago")
        XCTAssertEqual(
            MonitoringContextPolicy.subtitle(
                serverName: "alpha", kind: .offline, lastUpdatedAge: 90, expectedInterval: 5),
            "alpha · Offline · last reading 1m ago")
    }

    func testBoundariesComeFromTheLocalClock() throws {
        let toDelayed = try XCTUnwrap(MonitoringContextPolicy.secondsUntilFreshnessChange(lastUpdatedAge: 2, expectedInterval: 5))
        XCTAssertEqual(toDelayed, 5.55, accuracy: 0.01)
        let toStale = try XCTUnwrap(MonitoringContextPolicy.secondsUntilFreshnessChange(lastUpdatedAge: 10, expectedInterval: 5))
        XCTAssertEqual(toStale, 5.05, accuracy: 0.01)
        XCTAssertNil(MonitoringContextPolicy.secondsUntilFreshnessChange(lastUpdatedAge: 100, expectedInterval: 5))
        XCTAssertNil(MonitoringContextPolicy.secondsUntilFreshnessChange(lastUpdatedAge: nil, expectedInterval: 5))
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
        XCTAssertTrue(InitialSyncPolicy.offersEscape(elapsed: 11, hasFailed: false))
        XCTAssertTrue(InitialSyncPolicy.offersEscape(elapsed: 1, hasFailed: true))
        XCTAssertFalse(InitialSyncPolicy.offersEscape(elapsed: 3, hasFailed: false))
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
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = t0.addingTimeInterval(5)
        XCTAssertEqual(RefreshFeedback.outcome(wasConnected: true, isConnected: true, updatedBefore: t0, updatedAfter: t1), .succeeded)
        XCTAssertEqual(RefreshFeedback.outcome(wasConnected: true, isConnected: true, updatedBefore: t0, updatedAfter: t0), .skipped)
        XCTAssertEqual(RefreshFeedback.outcome(wasConnected: true, isConnected: false, updatedBefore: t0, updatedAfter: t0), .failed)
        XCTAssertEqual(RefreshFeedback.outcome(wasConnected: false, isConnected: false, updatedBefore: nil, updatedAfter: nil), .failed)
    }
}
