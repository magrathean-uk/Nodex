import Foundation
import Testing

/// Issue #215: a row of the Snippets screen shows progress until each of its own sends returned. Compiles the
/// screen's real tap, confirm and run (cut by name) over the real queue of `SnippetModeRuntimeTests`, whose fake
/// client withholds a reply until the scenario releases it, so the order of the replies is fixed.
struct SnippetProgressRuntimeTests {
    private static let screen = #"""
        extension HostConfig { var displayName: String { tmuxSessionName ?? "" } }
        extension SettingsState {
            var snippetTargetName: String { viewModel.hostConfig.displayName }
            var snippetTargetID: UUID { viewModel.hostConfig.id }
        }
        @MainActor
        final class SnippetsScreen {
            let settings: SettingsState
            var status: ToolStatusMessage?
            var runs = SnippetRuns()
            var pendingSnippet: PendingSnippetRun?
            init(_ settings: SettingsState) { self.settings = settings }

        """#

    private static let scenarios = #"""
        }
        let disk = QuickCommandSnippet(title: "Disk", command: "df", mode: .insertOnly)
        let load = QuickCommandSnippet(title: "Load", command: "uptime", mode: .insertOnly)
        let date = QuickCommandSnippet(title: "Date", command: "date", mode: .sendWithConfirmation)

        @MainActor func overlap(
            _ label: String, _ second: QuickCommandSnippet, firstFails: Bool = false, switches: Bool = false
        ) async {
            let vm = AppViewModel()
            vm.hostConfig.tmuxSessionName = "web-1"
            let client = vm.sshClient
            let screen = SnippetsScreen(SettingsState(viewModel: vm))
            func show(_ step: String) {
                let busy = [disk, load, date].filter { screen.runs.isBusy(rowID: $0.id) }.map(\.title)
                let status = screen.status.map { ($0.isFailure ? "failed " : "ok ") + $0.text } ?? "none"
                print("\(label) \(step) \(busy) " + status.replacingOccurrences(of: "\n", with: " | "))
            }
            await client.holdNextLiteralWrite()
            if firstFails { await client.loseNextAnswer() }
            screen.tap(disk)
            await waitUntil("the first text is in flight") { await client.literalHeld }
            let tail = vm.tmuxSendTail
            screen.tap(second)
            if let pending = screen.pendingSnippet {
                show("asked")
                screen.pendingSnippet = nil
                show("cancelled")
                screen.confirm(pending)
            }
            await waitUntil("the second send has joined the queue") { vm.tmuxSendTail != tail }
            show("both")
            if switches { vm.hostConfig = HostConfig(tmuxSessionName: "web-2") }
            let sent = await client.sent.count
            await client.holdNextLiteralWrite()
            await client.releaseHeld()
            await waitUntil("the first result is shown") { screen.status != nil }
            if !switches {
                await waitUntil("the second text is in flight") { await client.sent.count > sent }
                show("first")
                let shown = screen.status
                await client.releaseHeld()
                await waitUntil("the second result is shown") { screen.status != shown || !screen.runs.isBusy(rowID: second.id) }
            } else {
                await waitUntil("the second send was refused") { !screen.runs.isBusy(rowID: second.id) }
            }
            show("last")
        }
        await overlap("rows", load)
        await overlap("same", disk)
        await overlap("confirm", date)
        await overlap("failed", load, firstFails: true)
        await overlap("switched", load, switches: true)
        """#

    @Test(.timeLimit(.minutes(5)))
    func progressLastsUntilEachOverlappingSendReturned() throws {
        let members = try ["func tap(", "func confirm(", "func run("].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/UI/Screens/Settings/Tools/SnippetsToolView.swift")
        }
        let lines = try SnippetModeRuntimeTests.run(
            scenarios: Self.screen + members.joined(separator: "\n\n") + Self.scenarios)
        let typed = "Typed without Enter. Tap Enter in tmux Workspace to run it."
        let lost = try #require(lines.first { $0.hasPrefix("failed first ") }?.components(separatedBy: "Disk on web-1: ").last)
        #expect(!lost.isEmpty)
        let expected = [
            #"rows both ["Disk", "Load"] none"#,
            #"rows first ["Load"] ok Disk on web-1: \#(typed)"#,
            "rows last [] ok Load on web-1: \(typed)",
            #"same both ["Disk"] none"#,
            #"same first ["Disk"] ok Disk on web-1: \#(typed)"#,
            "same last [] ok Disk on web-1: \(typed)",
            // The open and the cancelled question send nothing, so only the first row is busy.
            #"confirm asked ["Disk"] none"#,
            #"confirm cancelled ["Disk"] none"#,
            #"confirm both ["Disk", "Date"] none"#,
            #"confirm first ["Date"] ok Disk on web-1: \#(typed)"#,
            "confirm last [] ok Date on web-1: Sent.",
            #"failed both ["Disk", "Load"] none"#,
            #"failed first ["Load"] failed Disk on web-1: \#(lost)"#,
            "failed last [] failed Disk on web-1: \(lost) | Load on web-1: \(typed)",
            #"switched both ["Disk", "Load"] none"#,
            "switched last [] failed Load on web-1: Not sent: the active server changed while this send waited.",
        ]
        #expect(lines == expected, "\(lines.joined(separator: "\n"))")
    }
}
