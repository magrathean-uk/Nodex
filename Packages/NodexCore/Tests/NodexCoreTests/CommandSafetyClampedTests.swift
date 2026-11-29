import XCTest

@testable import NodexCore

/// Regression coverage for the two former-`try!` sites in CommandSafety:
/// `BoundedRemoteInt.clamped` and `TmuxSessionName.defaultName`. Both used
/// `try!` until G6; both are now backed by private `unchecked` initializers
/// that bypass validation only when the call site has proven safety by
/// construction.
///
/// These tests lock in the contract so a future refactor can't reintroduce
/// the unreachable-throw runtime-crash class.
final class CommandSafetyClampedTests: XCTestCase {
    // MARK: - BoundedRemoteInt.clamped

    func testClampedBelowRangeReturnsMin() {
        XCTAssertEqual(BoundedRemoteInt.clamped(-10, min: 1, max: 100).value, 1)
    }

    func testClampedAboveRangeReturnsMax() {
        XCTAssertEqual(BoundedRemoteInt.clamped(500, min: 1, max: 100).value, 100)
    }

    func testClampedInRangePassesThrough() {
        XCTAssertEqual(BoundedRemoteInt.clamped(50, min: 1, max: 100).value, 50)
    }

    func testClampedAtMinBoundaryAccepts() {
        XCTAssertEqual(BoundedRemoteInt.clamped(1, min: 1, max: 100).value, 1)
    }

    func testClampedAtMaxBoundaryAccepts() {
        XCTAssertEqual(BoundedRemoteInt.clamped(100, min: 1, max: 100).value, 100)
    }

    func testClampedHandlesIntExtremesWithoutCrashing() {
        // The whole point of replacing try! — these inputs would have
        // tripped the unreachable throw if the bounding math regressed.
        XCTAssertEqual(BoundedRemoteInt.clamped(.min, min: 1, max: 100).value, 1)
        XCTAssertEqual(BoundedRemoteInt.clamped(.max, min: 1, max: 100).value, 100)
    }

    func testClampedHandlesNegativeRange() {
        XCTAssertEqual(BoundedRemoteInt.clamped(0, min: -1000, max: -1).value, -1)
        XCTAssertEqual(BoundedRemoteInt.clamped(-2000, min: -1000, max: -1).value, -1000)
        XCTAssertEqual(BoundedRemoteInt.clamped(-500, min: -1000, max: -1).value, -500)
    }

    // MARK: - TmuxSessionName.defaultName

    func testDefaultNameEmptyPrefixUsesServerFallback() {
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "").rawValue,
            "nodex_server"
        )
    }

    func testDefaultNameAllowsPureAlphanumPrefix() {
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "abc123").rawValue,
            "nodex_abc123"
        )
    }

    func testDefaultNameLowercasesInput() {
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "ABCdef").rawValue,
            "nodex_abcdef"
        )
    }

    func testDefaultNameFiltersNonAlphanumericCharacters() {
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "abc-123!@#").rawValue,
            "nodex_abc123"
        )
    }

    func testDefaultNameCapsCleanedSuffixAtEightCharacters() {
        // 12-char alphanum prefix → cleaned to 8 chars max.
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "abcdefghijkl").rawValue,
            "nodex_abcdefgh"
        )
    }

    func testDefaultNameHandlesAllNonAlphanumInputViaFallback() {
        // Filter strips everything → empty cleaned → fallback "server".
        XCTAssertEqual(
            TmuxSessionName.defaultName(serverIDPrefix: "!@#$%^&*()").rawValue,
            "nodex_server"
        )
    }

    func testDefaultNameOutputAlwaysPassesPublicValidation() {
        // The whole point of the unchecked init bypass is that the composed
        // name MUST satisfy the public throwing init's invariants. Verify
        // by re-parsing every produced name through the public init.
        let inputs = ["", "abc", "ABC123", "abc-def", "with spaces", "!@#",
                      "abcdefghijklmnop", "MixedCASE-123_xyz"]
        for input in inputs {
            let produced = TmuxSessionName.defaultName(serverIDPrefix: input)
            // Round-trip: feed produced.rawValue through the public init.
            // Should never throw; if it did, the unchecked bypass would be
            // unsafe.
            XCTAssertNoThrow(
                try TmuxSessionName(produced.rawValue),
                "input=\(input) produced=\(produced.rawValue)"
            )
        }
    }

    // MARK: - Sanity: public throwing init still rejects bad input

    func testTmuxSessionNameRejectsLeadingDash() {
        XCTAssertThrowsError(try TmuxSessionName("-bad"))
    }

    func testTmuxSessionNameRejectsSpaces() {
        XCTAssertThrowsError(try TmuxSessionName("bad name"))
    }

    func testTmuxSessionNameRejectsTooLongInput() {
        XCTAssertThrowsError(try TmuxSessionName(String(repeating: "a", count: 65)))
    }

    func testRecentJournalWindowBuildsBoundedSinceUntilRange() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let command = try HardenedCommandBuilder.recentJournalWindow(
            minutesBack: 30,
            lines: 400,
            useRoot: false,
            windowEnd: end
        )

        XCTAssertTrue(command.contains("--since='2023-11-14 21:43:20 UTC'"))
        XCTAssertTrue(command.contains("--until='2023-11-14 22:13:20 UTC'"))
        XCTAssertTrue(command.contains("--lines=400"))
    }

    func testServiceJournalWindowBuildsBoundedServiceQuery() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let command = try HardenedCommandBuilder.serviceJournalWindow(
            unit: "nginx.service",
            minutesBack: 45,
            lines: 200,
            useRoot: false,
            windowEnd: end
        )

        XCTAssertTrue(command.contains("journalctl -u 'nginx.service'"))
        XCTAssertTrue(command.contains("--since='2023-11-14 21:28:20 UTC'"))
        XCTAssertTrue(command.contains("--until='2023-11-14 22:13:20 UTC'"))
        XCTAssertTrue(command.contains("--lines=200"))
    }

    func testServiceDetailsBuildsSafeSystemctlShowCommand() throws {
        let command = try HardenedCommandBuilder.serviceDetails(
            unit: "nginx.service",
            useRoot: true
        )

        XCTAssertTrue(command.contains("sudo -n sh -c"))
        XCTAssertTrue(command.contains("systemctl show"))
        XCTAssertTrue(command.contains("nginx.service"))
        XCTAssertTrue(command.contains("--property=Id,Description,LoadState,ActiveState,SubState,UnitFileState,Result,MainPID,ExecMainStatus,ExecMainCode,FragmentPath,User,ActiveEnterTimestamp,ExecMainStartTimestamp,ExecMainExitTimestamp"))
    }

    func testDockerEventsBuildsBoundedContainerQuery() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let command = try HardenedCommandBuilder.dockerEvents(
            binary: .docker,
            container: "api",
            sinceMinutes: 90,
            windowEnd: end
        )

        XCTAssertTrue(command.contains("docker events"))
        XCTAssertTrue(command.contains("--filter type=container"))
        XCTAssertTrue(command.contains("--filter container='api'"))
        XCTAssertTrue(command.contains("--since '2023-11-14T20:43:20Z'"))
        XCTAssertTrue(command.contains("--until '2023-11-14T22:13:20Z'"))
        XCTAssertTrue(command.contains("--format '{{json .}}'"))
    }

    func testTmuxSendLiteralEndsOptionsBeforeText() throws {
        XCTAssertEqual(try HardenedCommandBuilder.tmuxSendLiteral(session: "main", text: "-l foo"), "tmux send-keys -t 'main' -l -- '-l foo'")
        XCTAssertTrue(try HardenedCommandBuilder.tmuxSendLiteral(session: "main", text: "-x").contains(" -- '-x'"))
    }
}
