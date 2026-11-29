import Foundation
import Testing
@testable import NodexCore

struct SnippetConfirmationTests {
    @Test func namesTheServerAndTheCommand() {
        let confirmation = ActionConfirmationPolicy.snippet(command: "rm -rf /tmp/cache", server: "web-1")
        #expect(confirmation.title.contains("web-1"))
        #expect(confirmation.message.contains("web-1"))
        #expect(confirmation.message.contains("rm -rf /tmp/cache"))
        #expect(!confirmation.confirmLabel.isEmpty)
    }

    @Test func blankServerNameFallsBack() {
        #expect(ActionConfirmationPolicy.snippet(command: "uptime", server: "  ").title.contains("this server"))
    }

    @Test func longCommandIsTruncatedForDisplayOnly() {
        let command = String(repeating: "a", count: 1_000)
        let message = ActionConfirmationPolicy.snippet(command: command, server: "web-1").message
        #expect(message.count < 600)
        #expect(message.contains("…"))
        #expect(!message.contains(command))
        // The shortest command that still fits is shown whole.
        let fits = String(repeating: "b", count: 200)
        #expect(ActionConfirmationPolicy.snippet(command: fits, server: "web-1").message.contains(fits))
    }

    @Test func pendingRunHoldsTheSnippetAndTheServerItNamed() {
        let snippet = QuickCommandSnippet(title: "t", command: "uptime", mode: .sendWithConfirmation)
        let server = UUID()
        let pending = PendingSnippetRun(snippet: snippet, serverID: server, serverName: "web-1")
        #expect(pending.serverID == server)
        #expect(pending.snippet == snippet)
        #expect(pending.confirmation == ActionConfirmationPolicy.snippet(command: "uptime", server: "web-1"))
        #expect(pending.isCurrent(shownServerID: server))
        #expect(!pending.isCurrent(shownServerID: UUID()))
    }
}
