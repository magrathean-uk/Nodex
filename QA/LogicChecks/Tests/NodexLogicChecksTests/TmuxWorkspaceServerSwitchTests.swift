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
        #expect(body(source, "sendCommand").contains("if case .success? = result { draft.clear(afterSending: sent) }"))
        // The field edits the draft itself, so that every edit is counted, and only a send that worked empties it.
        #expect(source.contains("text: $draft.text"))
        #expect(source.components(separatedBy: "draft.clear(").count == 2)
        #expect(!source.contains("draft.text = "))
    }

    private static let view = "Nodex/UI/Screens/Settings/Tools/TmuxWorkspaceView.swift"

    /// The view's own send, result guard, automatic capture and server switch (cut by name from the view), against
    /// settings that hold back the answer of a send.
    private static func program() throws -> String {
        func cut(_ start: String, from path: String = view) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let onSwitch = try cut(".onChange(of: settings.selectedServerID)")
        let bodyStart = try #require(onSwitch.range(of: "{ _, _ in"))
        let members = try [
            "private func captureIfNothingShown(", "private func sendCommand(", "private func captureAfterInput(",
            "private func capture(", "@discardableResult\n    private func runAction(", "private func resultForShownServer(",
        ].map { try cut($0).replacingOccurrences(of: "private func", with: "func") }
        return try """
            import NodexCore

            \(cut("enum QuickActionResult: Sendable {", from: "Nodex/Models/Models.swift"))
            \(cut("private struct PendingTmuxKill {"))

            @MainActor final class FakeSettings {
                var selectedServerID: UUID?
                var sent: [(text: String, server: UUID)] = []
                var answer: CheckedContinuation<QuickActionResult, Never>?
                func sendToTmuxWorkspace(_ text: String, expectedServerID: UUID) async -> QuickActionResult {
                    sent.append((text, expectedServerID))
                    return await withCheckedContinuation { answer = $0 }
                }
                func captureTmuxWorkspace(lines: Int) async -> QuickActionResult { .success("screen") }
            }

            @MainActor final class Workspace {
                let settings = FakeSettings()
                let isReachable = true
                var draft = CommandDraft()
                var output = ""
                var outputAt: Date?
                var latestAttemptFailed = false
                var status: ToolStatusMessage?
                var isWorking = false
                private var pendingKill: PendingTmuxKill?
                var serverGeneration = 0

                func select(_ id: UUID) {
                    settings.selectedServerID = id
                    \(onSwitch[bodyStart.upperBound...].dropLast())
                }

                \(members.joined(separator: "\n\n"))
            }
            """ + SourceHarness.waitUntil + #"""

            let composed = "echo caf\u{E9}", decomposed = "echo cafe\u{301}"
            let edits: [(String, [String])] = [
                ("unchanged", []), ("retyped", ["", composed]), ("different", ["uptime"]), ("other-bytes", [decomposed]),
            ]

            @MainActor func check(_ route: String, _ outcome: String, _ edit: (name: String, steps: [String])) async -> String {
                let a = UUID(), b = UUID()
                let workspace = Workspace()
                workspace.select(a)
                workspace.draft.text = composed
                let send = Task { await workspace.sendCommand(to: a) }
                await waitUntil("the send is on its way") { workspace.settings.answer != nil }
                if route != "A" { workspace.select(b) }
                if route == "ABA" { workspace.select(a) }
                for step in edit.steps { workspace.draft.text = step }
                let before = Array(workspace.draft.text.utf8)
                workspace.settings.answer?.resume(returning: outcome == "success" ? .success("Sent.") : .failure("Refused."))
                await send.value
                let after = Array(workspace.draft.text.utf8)
                let field = after == before ? "kept" : after.isEmpty ? "cleared" : "altered"
                let sent = workspace.settings.sent
                let once = sent.count == 1 && sent[0].server == a && Array(sent[0].text.utf8) == Array(composed.utf8)
                return "\(route) \(outcome) \(edit.name): \(field) once=\(once) status=\(workspace.status?.text ?? "none")"
                    + " screen=\(workspace.output)"
            }

            var checks: [Task<String, Never>] = []
            for route in ["A", "AB", "ABA"] {
                for outcome in ["success", "failure"] {
                    for edit in edits { checks.append(Task { await check(route, outcome, edit) }) }
                }
            }
            for check in checks { print(await check.value) }
            """#
    }

    /// The answer of a send comes late: after an edit, after a switch to another server, or after a switch there and
    /// back. Only a success for the draft that is still in the field clears it, and nothing is sent again.
    @Test(.timeLimit(.minutes(5)))
    func aLateAnswerClearsOnlyTheDraftThatWasSent() throws {
        let lines = try SourceHarness.run(sourceFiles: [], program: Self.program(), linkNodexCore: true)
            .split(separator: "\n").map(String.init)
        var expected: [String] = []
        for route in ["A", "AB", "ABA"] {
            for (outcome, message) in [("success", "Sent."), ("failure", "Refused.")] {
                for edit in ["unchanged", "retyped", "different", "other-bytes"] {
                    let field = route == "A" && outcome == "success" && edit == "unchanged" ? "cleared" : "kept"
                    let status = route == "A" ? message : "none"
                    expected.append("\(route) \(outcome) \(edit): \(field) once=true status=\(status) screen=screen")
                }
            }
        }
        #expect(lines == expected)
    }
}
