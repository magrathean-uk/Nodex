import Foundation
import Testing

/// The tmux workspace stays pushed while the server is switched elsewhere, so what it shows and confirms
/// has to follow the selected server.
struct TmuxWorkspaceServerSwitchTests {
    private func workspaceSource() throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text("Nodex/UI/Screens/Settings/Tools/TmuxWorkspaceView.swift"))
    }

    @Test
    func switchingServerClearsTheScrollbackAndTheKillAlert() throws {
        let source = try workspaceSource()
        let start = try #require(source.range(of: ".onChange(of: settings.selectedServerID)"))
        let end = try #require(source.range(of: ".onChange(of: settings.connectionState)"))
        let change = String(source[start.lowerBound..<end.lowerBound])
        for reset in ["outputAt = nil", "status = nil", "latestAttemptFailed = false",
                      "pendingKill = nil", "serverGeneration += 1"] {
            #expect(change.contains(reset), "\(reset)")
        }
        // The prompt holds the server it names, and confirming checks that this one is still shown.
        #expect(source.contains("PendingTmuxKill(serverID: server.id, serverName: server.displayName)"))
        #expect(source.contains("guard pending.serverID == settings.selectedServerID else { return }"))
        // The task can start after a switch: each action carries the server that was on screen at the tap.
        for call in ["killTmuxWorkspace(expectedServerID: pending.serverID)", "interruptTmuxWorkspace(expectedServerID: serverID)",
                     "sendCommand(to: serverID)", "pressEnterInTmuxWorkspace(expectedServerID: serverID)",
                     "sendToTmuxWorkspace(command, expectedServerID: serverID)"] {
            #expect(source.contains(call), "\(call)")
        }
    }

    @Test
    func aResultForThePreviousServerIsDropped() throws {
        let source = try workspaceSource()
        let body = DestructiveActionConfirmationSourceTests.functionBody
        let check = "guard generation == serverGeneration, serverID == settings.selectedServerID else { return nil }"
        #expect(body(source, "resultForShownServer").contains(check))
        // Only that function runs an action, so no result reaches the screen without the check.
        for name in ["capture", "runAction"] {
            #expect(body(source, name).contains("await resultForShownServer"), "\(name)")
        }
        #expect(source.components(separatedBy: "await action()").count == 2)
        #expect(source.components(separatedBy: "settings.captureTmuxWorkspace(").count == 2)
    }

    /// Only a capture replaces the shown screen, whatever its length, and one that ran by itself after a failed
    /// send leaves the failure and the typed command in place.
    @Test
    func capturesAndActionMessagesStayApart() throws {
        let source = try workspaceSource()
        let body = DestructiveActionConfirmationSourceTests.functionBody
        #expect(source.components(separatedBy: "output = text").count == 2)
        #expect(body(source, "capture").contains("output = text"))
        #expect(body(source, "capture").contains("if !automatic { status = nil }"))
        #expect(body(source, "captureAfterInput").contains("capture(automatic: true)"))
        #expect(body(source, "sendCommand").contains("if case .failure? = result {"))
    }
}
