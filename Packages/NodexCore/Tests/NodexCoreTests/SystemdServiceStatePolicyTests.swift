import XCTest

@testable import NodexCore

final class SystemdServiceStatePolicyTests: XCTestCase {
    func testActiveRunningIsRunning() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "running"),
            .running
        )
    }

    func testActiveExitedOneshotIsExitedNotRunning() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "exited"),
            .other("exited")
        )
    }

    func testFinishedOneshotWithFailedResultIsStillFailed() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "loaded", active: "active", sub: "exited", result: "exit-code"),
            .failed
        )
    }

    func testRunningCountExcludesFinishedOneshots() {
        let units: [(String, String)] = [
            ("active", "running"), ("active", "exited"), ("active", "exited"),
            ("active", "listening"), ("inactive", "dead"), ("failed", "failed"),
        ]
        let running = units.filter {
            SystemdServiceStatePolicy.classify(load: "loaded", active: $0.0, sub: $0.1) == .running
        }
        XCTAssertEqual(running.count, 2)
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
