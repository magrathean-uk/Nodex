import Foundation
import Testing

/// The tmux workspace stays pushed while the server is switched elsewhere, so what it shows and confirms
/// has to follow the selected server.
struct TmuxWorkspaceServerSwitchTests {
    private func workspaceSource() throws -> String {
        let text = SourceScan.stripCommentsAndStrings(try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/SettingsToolsSection.swift"),
            encoding: .utf8
        ))
        let start = try #require(text.range(of: "struct TmuxWorkspaceView"))
        let end = try #require(text.range(of: "struct DiagnosticsToolView"))
        return String(text[start.lowerBound..<end.lowerBound])
    }

    @Test
    func switchingServerClearsTheScrollbackAndTheKillAlert() throws {
        let source = try workspaceSource()
        let start = try #require(source.range(of: ".onChange(of: settings.selectedServerID)"))
        let end = try #require(source.range(of: ".onChange(of: settings.connectionState)"))
        let change = String(source[start.lowerBound..<end.lowerBound])
        for reset in ["outputAt = nil", "statusMessage = nil", "latestAttemptFailed = false",
                      "showKillConfirmation = false", "serverGeneration += 1"] {
            #expect(change.contains(reset), "\(reset)")
        }
        #expect(source.contains("guard let serverID = killServerID, serverID == settings.selectedServerID else { return }"))
        // The task can start after a switch: each action carries the server that was on screen at the tap.
        for call in ["killTmuxWorkspace(expectedServerID: serverID)", "interruptTmuxWorkspace(expectedServerID: serverID)",
                     "sendCommand(to: serverID)", "sendToTmuxWorkspace(command, expectedServerID: serverID)"] {
            #expect(source.contains(call), "\(call)")
        }
    }

    @Test
    func aResultForThePreviousServerIsDropped() throws {
        let source = try workspaceSource()
        let run = try #require(source.range(of: "func runAction("))
        let body = String(source[run.lowerBound...])
        let check = try #require(body.range(of: "generation == serverGeneration, serverID == settings.selectedServerID"))
        let show = try #require(body.range(of: "output = message"))
        #expect(check.lowerBound < show.lowerBound)
    }
}
