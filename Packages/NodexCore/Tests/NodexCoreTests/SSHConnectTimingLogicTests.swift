import XCTest
@testable import NodexCore

final class SSHConnectTimingLogicTests: XCTestCase {
    // MARK: - Empty / partial state

    func testEmptyTimingProducesAllNotApplicable() {
        let timing = SSHConnectTimingLogic()
        XCTAssertEqual(
            timing.summaryLine(),
            "connect.timing tcp=n/a hostkey=n/a auth=n/a total=n/a"
        )
        XCTAssertNil(timing.totalMillis)
    }

    func testPartialPhaseRendersAsNotApplicable() {
        var timing = SSHConnectTimingLogic()
        timing.recordStart(.tcp, at: 0.0) // start without end
        XCTAssertEqual(
            timing.summaryLine(),
            "connect.timing tcp=n/a hostkey=n/a auth=n/a total=n/a"
        )
    }

    // MARK: - Math

    func testRecordsMillisecondsCorrectly() {
        var timing = SSHConnectTimingLogic()
        timing.recordStart(.tcp, at: 1.000)
        timing.recordEnd(.tcp, at: 1.012)
        timing.recordStart(.hostKey, at: 1.100)
        timing.recordEnd(.hostKey, at: 1.108)
        timing.recordStart(.auth, at: 1.012)
        timing.recordEnd(.auth, at: 1.252)

        XCTAssertEqual(timing.phases[.tcp]?.durationMillis, 12)
        XCTAssertEqual(timing.phases[.hostKey]?.durationMillis, 8)
        XCTAssertEqual(timing.phases[.auth]?.durationMillis, 240)
        XCTAssertEqual(timing.totalMillis, 252) // 1.252 - 1.000

        XCTAssertEqual(
            timing.summaryLine(),
            "connect.timing tcp=12ms hostkey=8ms auth=240ms total=252ms"
        )
    }

    func testNegativeDeltasClampToZero() {
        // Defensive: monotonic clocks shouldn't regress, but if they do
        // (testing fakes, nanosecond rounding) we don't want negative ms.
        var timing = SSHConnectTimingLogic()
        timing.recordStart(.tcp, at: 5.0)
        timing.recordEnd(.tcp, at: 4.0)
        XCTAssertEqual(timing.phases[.tcp]?.durationMillis, 0)
    }

    func testRoundsToNearestMillisecond() {
        var timing = SSHConnectTimingLogic()
        timing.recordStart(.tcp, at: 0.0)
        timing.recordEnd(.tcp, at: 0.0014) // 1.4ms → rounds to 1
        XCTAssertEqual(timing.phases[.tcp]?.durationMillis, 1)

        timing.recordStart(.auth, at: 0.0)
        timing.recordEnd(.auth, at: 0.0015) // 1.5ms → banker's rounding → 2
        XCTAssertEqual(timing.phases[.auth]?.durationMillis, 2)
    }

    // MARK: - First-start / last-end tracking

    func testFirstStartTracksEarliestRegardlessOfOrder() {
        var timing = SSHConnectTimingLogic()
        timing.recordStart(.auth, at: 5.0)
        timing.recordStart(.tcp, at: 1.0) // earlier — must update firstStart
        timing.recordStart(.hostKey, at: 3.0)
        XCTAssertEqual(timing.firstStart, 1.0)
    }

    func testLastEndTracksLatestRegardlessOfOrder() {
        var timing = SSHConnectTimingLogic()
        timing.recordEnd(.tcp, at: 1.0)
        timing.recordEnd(.auth, at: 5.0)
        timing.recordEnd(.hostKey, at: 3.0) // earlier than auth — must NOT replace
        XCTAssertEqual(timing.lastEnd, 5.0)
    }

    // MARK: - Redaction safety (by construction)

    func testSummaryContainsOnlyPhaseNamesAndIntegers() {
        // No user-supplied strings ever reach the summary. The format is
        // fixed: prefix, phase=Xms, total=Xms. Verify with a populated case.
        var timing = SSHConnectTimingLogic()
        for phase in SSHConnectTimingLogic.Phase.allCases {
            timing.recordStart(phase, at: 0.0)
            timing.recordEnd(phase, at: 0.123)
        }
        let line = timing.summaryLine()
        // Allowed characters: ASCII letters, digits, =, space, period, slash, dash, ms.
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "=. /-"))
        XCTAssertTrue(
            line.unicodeScalars.allSatisfy { allowed.contains($0) },
            "summary line contains unexpected chars: \(line)"
        )
        XCTAssertFalse(line.contains("@"), "no usernames")
        XCTAssertFalse(line.contains(":"), "no host:port")
    }

    func testCustomPrefixRespectsTheCallerLabel() {
        let timing = SSHConnectTimingLogic()
        XCTAssertTrue(timing.summaryLine(prefix: "ssh.attempt").hasPrefix("ssh.attempt "))
    }

    // MARK: - Phase iteration order is stable

    func testPhaseAllCasesOrderIsTcpHostKeyAuth() {
        // Summary-line order depends on this — keep the contract stable.
        XCTAssertEqual(
            SSHConnectTimingLogic.Phase.allCases,
            [.tcp, .hostKey, .auth]
        )
    }
}
