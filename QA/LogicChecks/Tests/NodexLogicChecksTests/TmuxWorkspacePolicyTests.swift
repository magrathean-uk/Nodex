import Foundation
import Testing
@testable import NodexLogicChecks

@Suite("Tmux workspace policy")
struct TmuxWorkspacePolicyTests {
    @Test func defaultSessionNameUsesStableNodexPrefix() {
        let id = UUID(uuidString: "12345678-ABCD-4000-9000-123456789ABC")!
        #expect(TmuxWorkspacePolicyLogic.defaultSessionName(for: id) == "nodex_12345678")
    }

    @Test func sessionNameSanitizationDropsShellCharacters() {
        let id = UUID(uuidString: "12345678-ABCD-4000-9000-123456789ABC")!
        #expect(TmuxWorkspacePolicyLogic.sanitizedSessionName("no dex; rm -rf /", fallbackID: id) == "nodexrm-rf")
        #expect(TmuxWorkspacePolicyLogic.sanitizedSessionName(";;&", fallbackID: id) == "nodex_12345678")
    }

    @Test func sendLiteralQuotesCommandText() {
        let command = TmuxWorkspacePolicyLogic.sendLiteralCommand(sessionName: "nodex_main", text: "echo 'hello'; reboot")
        #expect(command == "tmux send-keys -t 'nodex_main' -l -- 'echo '\"'\"'hello'\"'\"'; reboot'")
    }

    @Test func sendLiteralDashLeadingTextIsNotParsedAsOptions() {
        #expect(TmuxWorkspacePolicyLogic.sendLiteralCommand(sessionName: "n", text: "-l foo") == "tmux send-keys -t 'n' -l -- '-l foo'")
        #expect(TmuxWorkspacePolicyLogic.sendLiteralCommand(sessionName: "n", text: "-x").contains(" -- '-x'"))
    }

    @Test func captureClampsLineCount() {
        #expect(TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 0).contains("-S -1"))
    }

    @Test func shellQuotedEscapesSingleQuotes() {
        // Matches the same `'"'"'` formula as SSHRuntimePolicyLogic.sudoWrapped
        // — round-trips through `sh -c` correctly.
        #expect(TmuxWorkspacePolicyLogic.shellQuoted("plain") == "'plain'")
        #expect(TmuxWorkspacePolicyLogic.shellQuoted("it's") == "'it'\"'\"'s'")
        #expect(TmuxWorkspacePolicyLogic.shellQuoted("") == "''")
    }

    @Test func ensureCommandComposesHasSessionAndNewSession() {
        let cmd = TmuxWorkspacePolicyLogic.ensureCommand(sessionName: "nodex_main")
        #expect(cmd.contains("tmux has-session -t 'nodex_main'"))
        #expect(cmd.contains("|| tmux new-session -d -s 'nodex_main'"))
        #expect(cmd.contains("2>/dev/null"))
    }

    @Test func sendEnterCommandUsesEnterKey() {
        let cmd = TmuxWorkspacePolicyLogic.sendEnterCommand(sessionName: "nodex_main")
        #expect(cmd == "tmux send-keys -t 'nodex_main' Enter")
    }

    @Test func interruptCommandUsesCtrlC() {
        let cmd = TmuxWorkspacePolicyLogic.interruptCommand(sessionName: "nodex_main")
        #expect(cmd == "tmux send-keys -t 'nodex_main' C-c")
    }

    @Test func captureClampsLinesToFiveThousandMax() {
        #expect(
            TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 50_000)
                .contains("-S -5000")
        )
        #expect(
            TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: .max)
                .contains("-S -5000")
        )
    }

    @Test func captureRangePassesThroughInBoundsLines() {
        #expect(
            TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 1)
                .contains("-S -1")
        )
        #expect(
            TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 500)
                .contains("-S -500")
        )
        #expect(
            TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 5_000)
                .contains("-S -5000")
        )
    }

    @Test func killCommandSwallowsErrorWithTrueFallback() {
        // `kill-session` on a non-existent session would error; the
        // `|| true` suffix swallows that so callers don't see a non-
        // zero exit code from a no-op cleanup.
        let cmd = TmuxWorkspacePolicyLogic.killCommand(sessionName: "nodex_main")
        #expect(cmd == "tmux kill-session -t 'nodex_main' 2>/dev/null || true")
    }

    @Test func sessionNameWithEmbeddedQuoteIsEscapedAcrossAllCommands() {
        // Defensive: a session name with an embedded single quote must
        // round-trip through every command builder. Tmux session names
        // shouldn't contain quotes (sanitization rejects them), but if
        // a caller bypasses sanitization, the shell escape protects.
        let name = "nodex'malicious"
        for cmd in [
            TmuxWorkspacePolicyLogic.ensureCommand(sessionName: name),
            TmuxWorkspacePolicyLogic.sendEnterCommand(sessionName: name),
            TmuxWorkspacePolicyLogic.interruptCommand(sessionName: name),
            TmuxWorkspacePolicyLogic.killCommand(sessionName: name),
        ] {
            // The escaped form must use the canonical `'"'"'` formula.
            #expect(cmd.contains("'nodex'\"'\"'malicious'"), "cmd=\(cmd)")
        }
    }
}
