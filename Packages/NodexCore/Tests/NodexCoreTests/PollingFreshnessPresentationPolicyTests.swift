import XCTest

@testable import NodexCore

final class PollingFreshnessPresentationPolicyTests: XCTestCase {
    func testUnavailablePresentationExplainsMissingSample() {
        let presentation = PollingFreshnessPresentationPolicy.presentation(
            lastUpdatedAge: nil,
            expectedInterval: 5
        )

        XCTAssertEqual(presentation.state, .unavailable)
        XCTAssertEqual(presentation.title, "Waiting")
        XCTAssertEqual(presentation.detail, "No successful refresh yet.")
    }

    func testLivePresentationShowsShortAge() {
        let presentation = PollingFreshnessPresentationPolicy.presentation(
            lastUpdatedAge: 4,
            expectedInterval: 5
        )

        XCTAssertEqual(presentation.state, .live)
        XCTAssertEqual(presentation.title, "Live")
        XCTAssertEqual(presentation.detail, "Updated 4s ago")
    }

    func testDelayedPresentationShowsDelayedTitleAndMinuteAge() {
        let presentation = PollingFreshnessPresentationPolicy.presentation(
            lastUpdatedAge: 70,
            expectedInterval: 30
        )

        XCTAssertEqual(presentation.state, .delayed)
        XCTAssertEqual(presentation.title, "Delayed")
        XCTAssertEqual(presentation.detail, "Updated 1m ago")
    }

    func testStalePresentationShowsHourAge() {
        let presentation = PollingFreshnessPresentationPolicy.presentation(
            lastUpdatedAge: 7_200,
            expectedInterval: 20
        )

        XCTAssertEqual(presentation.state, .stale)
        XCTAssertEqual(presentation.title, "Stale")
        XCTAssertEqual(presentation.detail, "Updated 2h ago")
    }

    func testAgeDescriptionRoundsSubSecondAgeToJustNow() {
        XCTAssertEqual(
            PollingFreshnessPresentationPolicy.ageDescription(lastUpdatedAge: 0.2),
            "just now"
        )
    }

    func testConvenienceJitteredIntervalOverloadStaysWithinTwentyPercentBand() {
        let value = PollingLifecyclePolicy.jitteredInterval(base: 10)
        XCTAssertGreaterThanOrEqual(value, 8)
        XCTAssertLessThanOrEqual(value, 12)
    }
}
