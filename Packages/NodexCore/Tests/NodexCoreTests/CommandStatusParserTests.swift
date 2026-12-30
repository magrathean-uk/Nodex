import Testing
import XCTest

@testable import NodexCore

/// Sacred-rule guard tests for `CommandStatusParser`, the pure-logic
/// half of the `__NODEX_STATUS__` marker contract documented in
/// `docs/SSH_COMMAND_PIPELINE.md:15` ("status-bearing commands carry
/// the `__NODEX_STATUS__` marker so direct-fallback channels can parse
/// exit status").
///
/// `SSHDirectCommandRunner` (app target) generates a marker
/// `__NODEX_STATUS__<UUID>__` per command, wraps the command as
/// `<cmd>; printf '\n__NODEX_STATUS__<UUID>__%d\n' "$?"`, and feeds
/// the output to this parser. Locking in the parser contract here
/// means any drift in either side fails fast.
final class CommandStatusParserTests: XCTestCase {

    // MARK: - Failure modes

    func testReturnsNilWhenMarkerAbsent() {
        let parser = CommandStatusParser()
        // Plain command output, no marker — happens when the wrapping
        // failed or the remote shell ate the trailer.
        let result = parser.parse(output: "no marker here\n", id: "abc")
        XCTAssertNil(result)
    }

    func testReturnsNilForIDMismatch() {
        let parser = CommandStatusParser()
        // Marker is present but with a different UUID — output
        // contamination from a previous command. Must not match.
        let output = "x\n__NODEX_STATUS__OTHER__0\n"
        let result = parser.parse(output: output, id: "expected-uuid")
        XCTAssertNil(result)
    }

    func testReturnsNilForOutOfRangeExitCode() {
        let parser = CommandStatusParser()
        let id = "rng"
        // Out-of-range codes (256, -2, 99999) must reject — only -1 or
        // 0...255 are valid POSIX exit codes plus our timeout sentinel.
        for code in [256, 999, -2, -100] {
            let output = "x\n__NODEX_STATUS__\(id)__\(code)\n"
            XCTAssertNil(
                parser.parse(output: output, id: id),
                "code \(code) should reject"
            )
        }
    }

    func testReturnsNilForNonNumericStatus() {
        let parser = CommandStatusParser()
        let id = "ascii"
        let output = "x\n__NODEX_STATUS__\(id)__not-a-number\n"
        XCTAssertNil(parser.parse(output: output, id: id))
    }

    // MARK: - Backwards search semantics

    func testBackwardsSearchPicksLastMarkerWhenDuplicated() {
        // Defensive: if a remote command somehow emits the marker in
        // its own stdout and then the trailer also fires, the parser
        // uses `.backwards` so the trailer wins. This protects against
        // a remote command accidentally embedding our marker.
        let parser = CommandStatusParser()
        let id = "dupe"
        let output = """
            __NODEX_STATUS__\(id)__99
            ignored body
            __NODEX_STATUS__\(id)__0

            """
        let result = parser.parse(output: output, id: id)
        XCTAssertEqual(result?.exitCode, 0)
        XCTAssertTrue(result?.body.contains("ignored body") == true)
    }
}

struct CommandStatusAcceptedTests {
    @Test("status-accepted", arguments: [
        ("hello world\n", "abcdef", 0),  // canonical marker
        ("stderr-mimicking output\n", "test123", 127),  // non-zero exit code
        // Boundaries of the accepted range: -1 (timeout sentinel), 0 (success),
        // 1...127 (typical), 128...255 (signal-derived).
        ("x\n", "boundary", -1),
        ("x\n", "boundary", 0),
        ("x\n", "boundary", 1),
        ("x\n", "boundary", 64),
        ("x\n", "boundary", 127),
        ("x\n", "boundary", 128),
        ("x\n", "boundary", 200),
        ("x\n", "boundary", 254),
        ("x\n", "boundary", 255),
        ("line1\nline2\n  indented\n", "multi", 0),  // a multiline body is preserved exactly
        ("", "empty", 0),  // empty body
    ] as [(String, String, Int)])
    func statusAccepted(_ row: (body: String, id: String, exitCode: Int)) throws {
        let output = "\(row.body)__NODEX_STATUS__\(row.id)__\(row.exitCode)\n"
        let result = try #require(CommandStatusParser().parse(output: output, id: row.id))
        #expect(result.body == row.body)
        #expect(result.exitCode == row.exitCode)
    }
}
