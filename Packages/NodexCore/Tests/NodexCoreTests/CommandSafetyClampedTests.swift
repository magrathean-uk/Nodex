import Testing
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
struct CommandSafetyClampTableTests {
    // MARK: - BoundedRemoteInt.clamped

    @Test("clamp-table", arguments: [
        (-10, 1, 100, 1),  // below the range
        (500, 1, 100, 100),  // above the range
        (50, 1, 100, 50),  // in the range
        (1, 1, 100, 1),  // at the minimum
        (100, 1, 100, 100),  // at the maximum
        // Int extremes must not crash.
        (Int.min, 1, 100, 1),
        (Int.max, 1, 100, 100),
        // A negative range.
        (0, -1000, -1, -1),
        (-2000, -1000, -1, -1000),
        (-500, -1000, -1, -500),
    ] as [(Int, Int, Int, Int)])
    func clampTable(_ row: (value: Int, min: Int, max: Int, expected: Int)) {
        #expect(BoundedRemoteInt.clamped(row.value, min: row.min, max: row.max).value == row.expected)
    }

    // MARK: - TmuxSessionName.defaultName

    /// The unchecked initializer skips validation, so every composed name must also pass the public one.
    @Test("default-name", arguments: [
        ("", "nodex_server"),  // empty prefix falls back to "server"
        ("abc123", "nodex_abc123"),
        ("ABCdef", "nodex_abcdef"),  // lowercased
        ("abc-123!@#", "nodex_abc123"),  // non-alphanumerics are filtered
        ("abcdefghijkl", "nodex_abcdefgh"),  // suffix is capped at eight characters
        ("!@#$%^&*()", "nodex_server"),  // nothing left after filtering
        ("abc", "nodex_abc"),
        ("ABC123", "nodex_abc123"),
        ("abc-def", "nodex_abcdef"),
        ("with spaces", "nodex_withspac"),
        ("!@#", "nodex_server"),
        ("abcdefghijklmnop", "nodex_abcdefgh"),
        ("MixedCASE-123_xyz", "nodex_mixedcas"),
    ])
    func defaultName(prefix: String, expected: String) {
        let produced = TmuxSessionName.defaultName(serverIDPrefix: prefix)
        #expect(produced.rawValue == expected)
        #expect(throws: Never.self) { try TmuxSessionName(produced.rawValue) }
    }
}

final class CommandSafetyClampedTests: XCTestCase {
    // MARK: - Sanity: public throwing init still rejects bad input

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
}
