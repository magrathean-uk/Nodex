import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guard for the `__NODEX_STATUS__` marker contract per
/// sacred rule 1 (docs/SSH_COMMAND_PIPELINE.md:15).
///
/// Two halves must agree on the marker shape:
///   - Producer: `Nodex/Services/SSH/Client/SSHDirectCommandRunner.swift`
///     constructs `__NODEX_STATUS__<UUID>__` and wraps the command as
///     `<cmd>; printf '\n<marker>%d\n' "$?"`.
///   - Consumer: `Packages/NodexCore/Sources/NodexCore/BoundedOutputBuffer.swift`
///     defines `CommandStatusParser` with default prefix `__NODEX_STATUS__`.
///
/// If either side drifts, status parsing silently breaks and direct-
/// fallback commands lose their exit codes. These tests fail fast on
/// any prefix-string drift and force the author to update both sides.
struct SSHStatusMarkerCheckTests {
    @Test
    func directRunnerUsesCanonicalStatusMarkerPrefix() throws {
        let runner = try String(
            contentsOf: SourceHarness.repoFile(
                "Nodex/Services/SSH/Client/SSHDirectCommandRunner.swift"),
            encoding: .utf8
        )
        // The producer constructs the marker as
        // `"__NODEX_STATUS__\(UUID().uuidString)__"`. Asserting the
        // literal prefix string appears verbatim catches a typo or
        // accidental rename.
        #expect(
            runner.contains("__NODEX_STATUS__"),
            "SSHDirectCommandRunner missing canonical __NODEX_STATUS__ marker"
        )
        // The marker is interpolated with a UUID string and capped with
        // `__` — pin the construction shape.
        #expect(
            runner.contains("__NODEX_STATUS__\\(UUID().uuidString)__"),
            "marker construction shape changed in SSHDirectCommandRunner"
        )
        // The wrap pattern `printf '\n<marker>%d\n' "$?"` must remain so
        // the parser's exit-code regex still matches.
        #expect(
            runner.contains("printf"),
            "expected printf-based status trailer in SSHDirectCommandRunner"
        )
        // The runner source escapes the surrounding quotes (Swift source
        // contains `\"$?\"`), so match the raw escaped sequence.
        #expect(
            runner.contains(#"\"$?\""#),
            #"expected escaped `\"$?\"` exit-code reference in SSHDirectCommandRunner"#
        )
    }

    @Test
    func parserDefaultPrefixMatchesProducer() throws {
        // The pure-logic parser default in NodexCore must agree with
        // the producer's literal. If either side changes, a mismatch
        // here breaks status extraction silently.
        let parserSource = try String(
            contentsOf: SourceHarness.repoFile(
                "Packages/NodexCore/Sources/NodexCore/BoundedOutputBuffer.swift"),
            encoding: .utf8
        )
        #expect(
            parserSource.contains(#"markerPrefix: String = "__NODEX_STATUS__""#),
            "CommandStatusParser default prefix changed — update SSHDirectCommandRunner to match"
        )
        // The exit-code range check: parser accepts -1 (timeout sentinel)
        // and 0...255 (POSIX). If this changes, document why.
        #expect(
            parserSource.contains("(0...255).contains(status) || status == -1"),
            "exit-code range check shape changed in CommandStatusParser"
        )
    }
}
