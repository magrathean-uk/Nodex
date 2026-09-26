import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guard for the `__NODEX_STATUS__` marker contract per
/// sacred rule 1 (docs/SSH_COMMAND_PIPELINE.md:15).
///
/// Two halves must agree on the marker shape:
///   - Producer: `Nodex/Services/SSH/Client/SSHDirectCommandRunner.swift`
///     constructs `__NODEX_STATUS__<UUID>__` and wraps the command as
///     `<cmd>\n_ns=$?\nprintf '\n<marker>%d\n' "$_ns"`.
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
        // Asserting the literal prefix string appears verbatim catches a typo
        // or accidental rename.
        #expect(
            runner.contains("__NODEX_STATUS__"),
            "SSHDirectCommandRunner missing canonical __NODEX_STATUS__ marker"
        )
        // The marker is interpolated with a per-command ID and capped with
        // `__` — pin the construction shape.
        #expect(
            runner.contains("let id = UUID().uuidString")
                && runner.contains("__NODEX_STATUS__\\(id)__"),
            "marker construction shape changed in SSHDirectCommandRunner"
        )
        // Capture `$?` on a new line so a trailing shell comment in the raw
        // command cannot comment out the status trailer.
        #expect(
            runner.contains(#"\n_ns=$?\nprintf"#),
            "expected newline-delimited status capture in SSHDirectCommandRunner"
        )
        // Runtime parsing must use the range-validating shared parser rather
        // than a second, weaker marker implementation.
        #expect(
            runner.contains("CommandStatusParser().parse(output: output, id: id)"),
            "direct runner must use the shared CommandStatusParser"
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
