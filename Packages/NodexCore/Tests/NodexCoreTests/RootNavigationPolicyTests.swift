import XCTest
@testable import NodexCore

final class RootNavigationPolicyTests: XCTestCase {
    func testContainersWordingAndDistinctSymbols() {
        XCTAssertEqual(RootDestination.containers.title, "Containers")
        let symbols = RootDestination.allCases.map(\.systemImage)
        XCTAssertEqual(Set(symbols).count, symbols.count)
        XCTAssertFalse(RootDestination.services.systemImage.hasPrefix("gearshape"))
    }

    func testIntentIdentifiersKeepStoredSpelling() {
        XCTAssertEqual(RootDestination(intentIdentifier: "docker"), .containers)
        XCTAssertEqual(RootDestination(intentIdentifier: "containers"), .containers)
        XCTAssertEqual(RootDestination(intentIdentifier: "nonsense"), .overview)
    }

    func testBusyStateIsScopedToServerAndScope() {
        let a = UUID(), b = UUID()
        var tracker = ScopedBusyTracker<String>()
        XCTAssertTrue(tracker.begin(server: a, scope: "docker"))
        XCTAssertFalse(tracker.begin(server: a, scope: "docker"))
        XCTAssertTrue(tracker.isBusy(server: a, scope: "docker"))
        XCTAssertFalse(tracker.isBusy(server: a, scope: "overview"))
        XCTAssertFalse(tracker.isBusy(server: b, scope: "docker"))
        tracker.end(server: a, scope: "docker")
        XCTAssertTrue(tracker.isIdle)
    }

    func testReadingsPrecedeSetupAndFleet() throws {
        for exception in [false, true] {
            let order = OverviewLayoutPolicy.order(showsConnection: true, hasException: exception)
            let metrics = try XCTUnwrap(order.firstIndex(of: .metrics))
            let alerts = try XCTUnwrap(order.firstIndex(of: .alerts))
            let tools = try XCTUnwrap(order.firstIndex(of: .tools))
            let fleet = try XCTUnwrap(order.firstIndex(of: .fleet))
            XCTAssertLessThan(metrics, tools)
            XCTAssertLessThan(metrics, fleet)
            XCTAssertLessThan(alerts, tools)
            XCTAssertEqual(order.contains(.exception), exception)
        }
    }

    func testConnectionCardIsLeftOutOnlyWhileReadingsAreLive() {
        func shows(_ kind: MonitoringConnectionKind, _ freshness: PollingFreshnessState, reconnecting: Bool = false) -> Bool {
            OverviewLayoutPolicy.showsConnection(kind: kind, isReconnecting: reconnecting, freshness: freshness)
        }
        XCTAssertFalse(shows(.connected, .live))
        XCTAssertTrue(shows(.connected, .live, reconnecting: true))
        for late in [PollingFreshnessState.unavailable, .delayed, .stale] { XCTAssertTrue(shows(.connected, late)) }
        // A recent reading does not make a lost connection live.
        for kind in [MonitoringConnectionKind.connecting, .reconnecting, .offline, .failed(message: "refused")] {
            XCTAssertTrue(shows(kind, .live))
        }
        XCTAssertEqual(OverviewLayoutPolicy.order(showsConnection: false, hasException: false).first, .metrics)
        XCTAssertEqual(OverviewLayoutPolicy.order(showsConnection: true, hasException: true).first, .connection)
    }

}

final class AppIconRenditionPolicyTests: XCTestCase {
    private typealias C = AppIconRenditionPolicy.Candidate
    private let files = [C(name: "Icon60", pixelWidth: 120), C(name: "Icon76", pixelWidth: 152), C(name: "Icon1024", pixelWidth: 1024)]

    func testPicksSmallestRenditionThatCoversTheDisplaySize() {
        // 90 pt at 3x needs 270 px: the 1024 px file, not the 152 px one.
        XCTAssertEqual(AppIconRenditionPolicy.best(from: files, pointSize: 90, scale: 3)?.name, "Icon1024")
        XCTAssertEqual(AppIconRenditionPolicy.best(from: files, pointSize: 60, scale: 2)?.name, "Icon60")
    }

    func testFallsBackToLargestAndToNothing() {
        let small = [C(name: "A", pixelWidth: 100), C(name: "B", pixelWidth: 150)]
        XCTAssertEqual(AppIconRenditionPolicy.best(from: small, pointSize: 90, scale: 3)?.name, "B")
        XCTAssertNil(AppIconRenditionPolicy.best(from: [], pointSize: 90, scale: 3))
        XCTAssertNil(AppIconRenditionPolicy.best(from: [C(name: "Bad", pixelWidth: 0)], pointSize: 90, scale: 3))
    }
}
