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
        #expect(command == "tmux send-keys -t 'nodex_main' -l 'echo '\"'\"'hello'\"'\"'; reboot'")
    }

    @Test func captureClampsLineCount() {
        #expect(TmuxWorkspacePolicyLogic.captureCommand(sessionName: "nodex", lines: 0).contains("-S -1"))
    }
}
