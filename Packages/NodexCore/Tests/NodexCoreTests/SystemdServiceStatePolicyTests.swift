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

    /// systemd reports a reload in the active state; the process keeps running.
    func testReloadingIsStillRunning() {
        for sub in ["reload", "reload-signal", "reload-notify"] {
            XCTAssertEqual(
                SystemdServiceStatePolicy.classify(load: "loaded", active: "reloading", sub: sub),
                .running
            )
        }
        XCTAssertEqual(SystemdServiceStatePolicy.transitionLabel(active: "reloading"), "Reloading")
    }

    func testStartingAndStoppingAreNeitherRunningNorStopped() {
        for sub in ["condition", "start-pre", "start", "start-post"] {
            XCTAssertEqual(
                SystemdServiceStatePolicy.classify(load: "loaded", active: "activating", sub: sub),
                .other("starting")
            )
        }
        // The old process can still hold its port and files for as long as the stop hangs.
        for sub in ["stop", "stop-sigterm", "stop-sigkill", "stop-post", "final-sigterm"] {
            XCTAssertEqual(
                SystemdServiceStatePolicy.classify(load: "loaded", active: "deactivating", sub: sub),
                .other("stopping")
            )
        }
        XCTAssertNil(SystemdServiceStatePolicy.transitionLabel(active: "inactive"))
    }

    func testMaskedUnitIsNotJustStopped() {
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "masked", active: "inactive", sub: "dead"),
            .other("masked")
        )
        XCTAssertEqual(
            SystemdServiceStatePolicy.classify(load: "masked", active: "active", sub: "running"),
            .running
        )
    }

    func testOnlyAnUnusedNameCountsAsNotInstalled() {
        XCTAssertTrue(SystemdServiceStatePolicy.isNotInstalled(load: "not-found", active: "inactive"))
        XCTAssertFalse(SystemdServiceStatePolicy.isNotInstalled(load: "not-found", active: "failed"))
        XCTAssertFalse(SystemdServiceStatePolicy.isNotInstalled(load: "not-found", active: "active"))
        XCTAssertFalse(SystemdServiceStatePolicy.isNotInstalled(load: "loaded", active: "inactive"))
    }

    func testOnlyStateWordsAnswerAStatusCheck() {
        XCTAssertTrue(SystemdServiceStatePolicy.isActiveStateWord("inactive"))
        XCTAssertTrue(SystemdServiceStatePolicy.isActiveStateWord("failed"))
        XCTAssertFalse(SystemdServiceStatePolicy.isActiveStateWord(""))
        XCTAssertFalse(SystemdServiceStatePolicy.isActiveStateWord("Failed to connect to bus: No such file or directory"))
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
