import Testing
import XCTest

@testable import NodexCore

final class SystemdServiceStatePolicyTests: XCTestCase {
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
}

struct SystemdUnitClassificationTests {
    struct Unit: Sendable {
        var load = "loaded"
        let active: String
        let sub: String
        var result: String? = nil
        var preferredFailed = false
        let expected: CanonicalSystemdServiceState
    }

    @Test(arguments: [
        Unit(active: "active", sub: "running", expected: .running),
        Unit(active: "active", sub: "listening", expected: .running),
        // A finished oneshot is exited, not running.
        Unit(active: "active", sub: "exited", expected: .other("exited")),
        // A finished oneshot with a failed result is still failed.
        Unit(active: "active", sub: "exited", result: "exit-code", expected: .failed),
        Unit(active: "inactive", sub: "dead", expected: .stopped),
        Unit(active: "failed", sub: "failed", expected: .failed),
        // A masked unit is not just stopped.
        Unit(load: "masked", active: "inactive", sub: "dead", expected: .other("masked")),
        Unit(load: "masked", active: "active", sub: "running", expected: .running),
        // Auto-restart needs attention.
        Unit(active: "activating", sub: "auto-restart", expected: .failed),
        // A failed result forces the failed state.
        Unit(active: "inactive", sub: "dead", result: "exit-code", expected: .failed),
        // A preferred failure overrides any other state.
        Unit(active: "active", sub: "running", preferredFailed: true, expected: .failed),
    ])
    func classifyUnit(_ unit: Unit) {
        let state = SystemdServiceStatePolicy.classify(
            load: unit.load, active: unit.active, sub: unit.sub,
            result: unit.result, preferredFailed: unit.preferredFailed)
        #expect(state == unit.expected)
    }
}
