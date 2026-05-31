import XCTest

@testable import NodexCore

final class SystemdServiceStatePolicyTests: XCTestCase {
    func testActiveRunningIsRunning() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "running"),
            .running
        )
    }

    func testActiveExitedIsStillRunningForOneshotServices() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "exited"),
            .running
        )
    }

    func testActiveReloadingIsStillRunning() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "reloading"),
            .running
        )
    }

    func testActivatingStartPreStaysTransitional() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "activating", sub: "start-pre"),
            .other("start-pre")
        )
    }

    func testAutoRestartIsFailedAttentionState() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "activating", sub: "auto-restart"),
            .failed
        )
    }

    func testFailedResultForcesFailedState() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(
                load: "loaded",
                active: "inactive",
                sub: "dead",
                result: "exit-code"
            ),
            .failed
        )
    }

    func testInactiveDeadIsStopped() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "inactive", sub: "dead"),
            .stopped
        )
    }

    func testPreferredFailedOverridesOtherState() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(
                load: "loaded",
                active: "active",
                sub: "running",
                preferredFailed: true
            ),
            .failed
        )
    }
}
