import XCTest
@testable import NodexCore

final class ServicesListingPolicyTests: XCTestCase {
    func testScheduledListingIsNotStaleWhenCoreReadingsAreFast() {
        // Core cadence 2s would call a 40s old listing stale; the services cadence is 30s minimum.
        var input = PollingPolicyInput(serverPollIntervalSeconds: 5)
        XCTAssertEqual(ServicesListingPolicy.freshness(lastSuccessAge: 40, input: input).state, .live)
        XCTAssertEqual(ServicesListingPolicy.freshness(lastSuccessAge: 80, input: input).state, .delayed)
        XCTAssertEqual(ServicesListingPolicy.freshness(lastSuccessAge: nil, input: input).state, .unavailable)
        // In Low Power Mode the list is read half as often, and that alone makes it neither late nor old.
        input.lowPowerMode = true
        XCTAssertEqual(ServicesListingPolicy.freshness(lastSuccessAge: 80, input: input).state, .live)
    }

    func testContentDistinguishesEmptyCases() {
        func c(connecting: Bool = false, listed: Bool = false, failed: Bool = false, total: Int = 0, filtered: Int = 0, search: Bool = false) -> ServicesListingPolicy.Content {
            ServicesListingPolicy.content(isConnecting: connecting, hasListedSuccessfully: listed, hasFailure: failed, totalCount: total, filteredCount: filtered, searchIsActive: search)
        }
        XCTAssertEqual(c(), .pendingFirstListing)
        XCTAssertEqual(c(failed: true), .fetchFailed)
        XCTAssertEqual(c(listed: true), .emptyServer)
        XCTAssertEqual(c(listed: true, total: 4, search: true), .noSearchMatches)
        XCTAssertEqual(c(listed: true, total: 4), .emptyFilter)
        XCTAssertEqual(c(listed: true, total: 4, filtered: 1, search: true), .rows)
        XCTAssertEqual(c(failed: true, total: 4, filtered: 2), .rows)
    }

    func testSimulatedStateAndAgreement() {
        XCTAssertEqual(ServicesListingPolicy.simulatedActiveState(forAction: "stop")?.active, "inactive")
        XCTAssertEqual(ServicesListingPolicy.simulatedActiveState(forAction: "restart")?.sub, "running")
        XCTAssertNil(ServicesListingPolicy.simulatedActiveState(forAction: "enable"))
        XCTAssertFalse(ServicesListingPolicy.detailAgreesWithRow(rowActiveState: "active", rowSubState: "running", detailActiveState: "inactive", detailSubState: "dead"))
        XCTAssertTrue(ServicesListingPolicy.detailAgreesWithRow(rowActiveState: "active", rowSubState: "running", detailActiveState: "Active", detailSubState: "running"))
        XCTAssertTrue(ServicesListingPolicy.detailAgreesWithRow(rowActiveState: "active", rowSubState: "running", detailActiveState: nil, detailSubState: nil))
    }
}
