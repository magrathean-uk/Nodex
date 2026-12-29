import Foundation
import Testing

/// Issue #22 (D51): a snippet's mode decides how it reaches the tmux workspace. Compiles the app's real
/// SettingsState.runSnippet, AppViewModel.sendToTmuxWorkspace and tmuxSessionName (cut by name) and the real
/// TmuxWorkspacePolicy (cut by name from SSHRuntimePolicy.swift), against a fake SSH client that records every command and text sent to the workspace.
/// Only the client and the view model's unrelated members are fakes.
struct SnippetModeRuntimeTests {
    static let helpers = "Nodex/App/AppViewModel+Helpers.swift"
    static let settingsState = "Nodex/Models/Stores/SettingsState.swift"

    static let prelude = #"""
        import Foundation
        import NodexCore

        struct HostConfig: Sendable {
            var id = UUID()
            var tmuxEnabled = true
            var tmuxSessionName: String? = "work"
        }
        enum ConnectionState: Equatable, Sendable { case disconnected, connected }
        enum QuickActionResult: Sendable {
            case success(String)
            case failure(String)
            case unknown(String)
            case sudoRefused(Bool, String)
        }

        /// Records what reaches the tmux send seam: the literal text typed, and an ENTER when Enter was pressed.
        actor SSHClient {
            enum CommandChannel { case ops }
            private(set) var sent: [String] = []
            private(set) var hosts: [UUID] = []
            private var holdNextLiteral = false
            private(set) var literalHeld = false
            private var release: CheckedContinuation<Void, Never>?
            /// The next literal write reaches tmux, then its reply is withheld until `releaseHeld()`.
            func holdNextLiteralWrite() { holdNextLiteral = true }
            func releaseHeld() { release?.resume(); release = nil }
            /// The next text reaches tmux, but its answer is lost.
            func loseNextAnswer() { losesNextAnswer = true }
            private var losesNextAnswer = false
            func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval, channel: CommandChannel) async throws -> String {
                hosts.append(server.id)
                if rawCommand.hasSuffix(" Enter") {
                    sent.append("ENTER")
                } else if rawCommand.contains("kill-session") {
                    sent.append("KILL")
                } else if rawCommand.contains("C-c") {
                    sent.append("INTERRUPT")
                } else {
                    sent.append("OTHER")
                }
                return ""
            }
            /// A text send: the text is terminal input, and must not be in the command as well.
            func execute(on server: HostConfig, rawCommand: String, input: String, timeout: TimeInterval) async throws -> String {
                hosts.append(server.id)
                if rawCommand.contains(input) { sent.append("EXPOSED") }
                if rawCommand.contains(" C-u ") { sent.append("CLEAR") }
                sent.append("TEXT:" + input)
                if !rawCommand.contains("tr -d") { sent.append("ENTER") }
                if holdNextLiteral {
                    holdNextLiteral = false
                    literalHeld = true
                    await withCheckedContinuation { release = $0 }
                }
                if losesNextAnswer {
                    losesNextAnswer = false
                    throw RemoteCommandOutcomeUnknown(lostBecause: "timed out", connectionDropped: false)
                }
                return ""
            }
        }

        @MainActor
        final class AppViewModel {
            enum HapticEvent { case selection, light, medium, heavy, success, warning, error }
            let sshClient = SSHClient()
            var hostConfig = HostConfig()
            var isDemoMode = false
            var connectionState: ConnectionState = .connected
            var tmuxSendTail: Task<Void, Never>?
            var tmuxInsertedServerIDs: Set<UUID> = []
            func triggerHaptic(_ event: HapticEvent) {}
        }

        @MainActor
        final class SettingsState {
            let viewModel: AppViewModel
            init(viewModel: AppViewModel) { self.viewModel = viewModel }
        }

        """#

    static func run(scenarios: String) throws -> [String] {
        let send = try ConnectionLifecycleRuntimeTests.declaration("func sendToTmuxWorkspace(", in: helpers)
        let sendNow = try ConnectionLifecycleRuntimeTests.declaration("func sendToTmuxWorkspaceNow(", in: helpers)
        let interrupt = try ConnectionLifecycleRuntimeTests.declaration("func interruptTmuxWorkspace(", in: helpers)
        let kill = try ConnectionLifecycleRuntimeTests.declaration("func killTmuxWorkspace(", in: helpers)
        let session = try ConnectionLifecycleRuntimeTests.declaration("func tmuxSessionName(", in: helpers)
        let rest = try ["func queuedTmuxSend(", "func tmuxRefusal(", "func pressEnterInTmuxWorkspace(", "func pressEnterInTmuxWorkspaceNow("]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: helpers) }
        let unknown = try ConnectionLifecycleRuntimeTests.declaration(
            "struct RemoteCommandOutcomeUnknown", in: "Nodex/Services/SSH/Client/SSHRuntimePolicy.swift")
        let snippet = try ConnectionLifecycleRuntimeTests.declaration("func runSnippet(", in: settingsState)
        let policy = try ConnectionLifecycleRuntimeTests.declaration(
            "enum TmuxWorkspacePolicy {", in: "Nodex/Services/SSH/Client/SSHRuntimePolicy.swift")
        let members = ([send, sendNow, interrupt, kill, session] + rest).joined(separator: "\n\n")
        let types = [prelude, unknown, policy].joined(separator: "\n")
        let program =
            types + SourceHarness.waitUntil + "\n\nextension AppViewModel {\n" + members + "\n}\n\nextension SettingsState {\n"
            + snippet + "\n}\n" + scenarios
        let output = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Runs one snippet the way a tap does (no confirmation yet) and prints what reached the workspace.
    static let tapScenarios = #"""
        func tap(_ label: String, _ mode: QuickCommandSnippetMode) async {
            let vm = await AppViewModel()
            let state = await SettingsState(viewModel: vm)
            let snippet = QuickCommandSnippet(title: "t", command: "df -hPT", mode: mode)
            _ = await state.runSnippet(snippet)
            print("\(label) \(await vm.sshClient.sent)")
        }
        await tap("insert", .insertOnly)
        await tap("confirm", .sendWithConfirmation)
        """#

    /// D51: insert-only types the command and never presses Enter; a snippet that needs confirmation sends
    /// nothing from the tap itself.
    @Test(.timeLimit(.minutes(5)))
    func tapInsertsOrWaitsForConfirmation() throws {
        let lines = try Self.run(scenarios: Self.tapScenarios)
        #expect(lines.contains(#"insert ["TEXT:df -hPT"]"#), "\(lines)")
        #expect(lines.contains("confirm []"), "\(lines)")
    }

    static let confirmedScenarios = #"""
        func confirmed(_ label: String, named: (HostConfig) -> UUID) async {
            let vm = await AppViewModel()
            let state = await SettingsState(viewModel: vm)
            let snippet = QuickCommandSnippet(title: "t", command: "df -hPT", mode: .sendWithConfirmation)
            let server = await vm.hostConfig
            _ = await state.runSnippet(snippet, confirmedFor: named(server))
            print("\(label) \(await vm.sshClient.sent)")
        }
        await confirmed("confirmed") { $0.id }
        await confirmed("other-server") { _ in UUID() }
        """#

    /// The confirm button sends once, with Enter, on the server the dialog named; the same confirmation
    /// for another server (the active one changed meanwhile) sends nothing.
    @Test(.timeLimit(.minutes(5)))
    func confirmationSendsOnlyOnTheServerItNamed() throws {
        let lines = try Self.run(scenarios: Self.confirmedScenarios)
        #expect(lines.contains(#"confirmed ["TEXT:df -hPT", "ENTER"]"#), "\(lines)")
        #expect(lines.contains("other-server []"), "\(lines)")
    }

    static let interleaveScenarios = #"""
        let vm = await AppViewModel()
        let state = await SettingsState(viewModel: vm)
        let date = QuickCommandSnippet(title: "d", command: "date;", mode: .sendWithConfirmation)
        let uptime = QuickCommandSnippet(title: "u", command: "uptime", mode: .insertOnly)
        let server = await vm.hostConfig
        await vm.sshClient.holdNextLiteralWrite()
        let first = Task { @MainActor in await state.runSnippet(date, confirmedFor: server.id) }
        await waitUntil("the first text is in flight") { await vm.sshClient.literalHeld }
        let tailBefore = await vm.tmuxSendTail
        let second = Task { @MainActor in await state.runSnippet(uptime) }
        // The second send has joined the queue once it replaced the tail.
        await waitUntil("the second send has joined the queue") { vm.tmuxSendTail != tailBefore }
        await vm.sshClient.releaseHeld()
        _ = await first.value
        _ = await second.value
        print("order \(await vm.sshClient.sent)")
        """#

    /// High 1: a confirmed send whose write is still in flight, then an insert-only tap. The Enter must
    /// follow the confirmed text directly; the later send runs after it and still presses no Enter.
    @Test(.timeLimit(.minutes(5)))
    func confirmedSendIsNotInterleavedWithALaterSend() throws {
        let lines = try Self.run(scenarios: Self.interleaveScenarios)
        #expect(lines.contains(#"order ["TEXT:date;", "ENTER", "TEXT:uptime"]"#), "\(lines)")
    }

    static let switchScenarios = #"""
        let vm = await AppViewModel()
        let state = await SettingsState(viewModel: vm)
        let date = QuickCommandSnippet(title: "d", command: "date;", mode: .sendWithConfirmation)
        let uptime = QuickCommandSnippet(title: "u", command: "uptime", mode: .sendWithConfirmation)
        let serverA = await vm.hostConfig
        await vm.sshClient.holdNextLiteralWrite()
        let first = Task { @MainActor in await state.runSnippet(date, confirmedFor: serverA.id) }
        await waitUntil("the first text is in flight") { await vm.sshClient.literalHeld }
        let tailBefore = await vm.tmuxSendTail
        let second = Task { @MainActor in await state.runSnippet(uptime, confirmedFor: serverA.id) }
        await waitUntil("the second send has joined the queue") { vm.tmuxSendTail != tailBefore }
        await MainActor.run { vm.hostConfig = HostConfig() }
        await vm.sshClient.releaseHeld()
        _ = await first.value
        let result = await second.value
        var failed = false
        if case .failure = result { failed = true }
        let hosts = await vm.sshClient.hosts
        print("switch \(await vm.sshClient.sent) \(failed) \(hosts.allSatisfy { $0 == serverA.id })")
        """#

    /// D62: a confirmed send queued behind another send must not run on a server other than the one that was
    /// active when it was queued. The first send finishes on A; the queued one sends nothing, not even Enter.
    @Test(.timeLimit(.minutes(5)))
    func queuedSendDoesNotRunOnAServerSwitchedToWhileWaiting() throws {
        let lines = try Self.run(scenarios: Self.switchScenarios)
        #expect(lines.contains(#"switch ["TEXT:date;", "ENTER"] true true"#), "\(lines)")
    }

    static let tappedScenarios = #"""
        let vm = await AppViewModel()
        let tappedOn = await vm.hostConfig.id
        func act(_ label: String) async {
            var failed = 0
            for result in [
                await vm.killTmuxWorkspace(expectedServerID: tappedOn),
                await vm.interruptTmuxWorkspace(expectedServerID: tappedOn),
                await vm.sendToTmuxWorkspace("date", expectedServerID: tappedOn),
            ] {
                if case .failure = result { failed += 1 }
            }
            print("\(label) \(await vm.sshClient.sent) \(failed)")
        }
        await MainActor.run { vm.hostConfig = HostConfig() }
        await act("switched")
        await MainActor.run { vm.hostConfig.id = tappedOn }
        await act("same")
        """#

    /// A Kill, Interrupt or Send tapped on one server, whose task starts after a switch, sends nothing to the other.
    @Test(.timeLimit(.minutes(5)))
    func workspaceActionsRunOnlyOnTheServerTheyWereTappedOn() throws {
        let lines = try Self.run(scenarios: Self.tappedScenarios)
        #expect(lines.contains("switched [] 3"), "\(lines)")
        #expect(lines.contains(#"same ["KILL", "INTERRUPT", "TEXT:date", "ENTER"] 0"#), "\(lines)")
    }

    static let insertedScenarios = #"""
        let vm = await AppViewModel()
        let id = await vm.hostConfig.id
        func shown(_ label: String) async { print("\(label) \(await vm.sshClient.sent)") }
        _ = await vm.sendToTmuxWorkspace("uptime", submit: false)
        _ = await vm.sendToTmuxWorkspace("ls")
        _ = await vm.sendToTmuxWorkspace("date")
        await shown("replaced")
        _ = await vm.sendToTmuxWorkspace("uptime", submit: false)
        _ = await vm.pressEnterInTmuxWorkspace(expectedServerID: id)
        _ = await vm.sendToTmuxWorkspace("ls")
        await shown("entered")
        await vm.sshClient.loseNextAnswer()
        _ = await vm.sendToTmuxWorkspace("df", submit: false)
        _ = await vm.sendToTmuxWorkspace("ls")
        await shown("lost")
        """#

    /// A text typed without Enter stays on the command line. The next send first clears it, so what runs is what the
    /// user sent and not both texts in one; Enter runs the inserted text itself. A lost answer counts as typed.
    @Test(.timeLimit(.minutes(5)))
    func anInsertedTextIsRunOrReplacedNeverJoined() throws {
        let lines = try Self.run(scenarios: Self.insertedScenarios)
        let replaced = [#""TEXT:uptime""#, #""CLEAR""#, #""TEXT:ls""#, #""ENTER""#, #""TEXT:date""#, #""ENTER""#]
        let entered = replaced + [#""TEXT:uptime""#, #""ENTER""#, #""TEXT:ls""#, #""ENTER""#]
        let lost = entered + [#""TEXT:df""#, #""CLEAR""#, #""TEXT:ls""#, #""ENTER""#]
        #expect(lines.contains("replaced [\(replaced.joined(separator: ", "))]"), "\(lines)")
        #expect(lines.contains("entered [\(entered.joined(separator: ", "))]"), "\(lines)")
        #expect(lines.contains("lost [\(lost.joined(separator: ", "))]"), "\(lines)")
    }

    static let offlineScenarios = #"""
        let vm = await AppViewModel()
        let id = await vm.hostConfig.id
        await MainActor.run { vm.connectionState = .disconnected }
        var failed = 0
        for result in [
            await vm.killTmuxWorkspace(expectedServerID: id),
            await vm.interruptTmuxWorkspace(expectedServerID: id),
            await vm.pressEnterInTmuxWorkspace(expectedServerID: id),
            await vm.sendToTmuxWorkspace("date", expectedServerID: id),
        ] {
            if case .failure = result { failed += 1 }
        }
        print("offline \(await vm.sshClient.hosts.count) \(failed)")
        """#

    /// After Disconnect the workspace sends nothing: any command would sign in to the server again.
    @Test(.timeLimit(.minutes(5)))
    func aDisconnectedServerGetsNoCommand() throws {
        let lines = try Self.run(scenarios: Self.offlineScenarios)
        #expect(lines.contains("offline 0 4"), "\(lines)")
        let capture = try ConnectionLifecycleRuntimeTests.declaration("func captureTmuxWorkspace(", in: Self.helpers)
        let check = try #require(capture.range(of: "if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }"))
        let contact = try #require(capture.range(of: "sshClient.execute("))
        #expect(check.lowerBound < contact.lowerBound)
    }

    static let longScenarios = #"""
        let vm = await AppViewModel()
        let state = await SettingsState(viewModel: vm)
        let command = "echo " + String(repeating: "x", count: 295)
        _ = await state.runSnippet(QuickCommandSnippet(title: "l", command: command, mode: .insertOnly))
        let sent = await vm.sshClient.sent
        print("long \(command.count) \(sent == ["TEXT:" + command])")
        """#

    /// Low 3: a command past the 200-character preview cutoff reaches the send seam whole.
    @Test(.timeLimit(.minutes(5)))
    func longCommandReachesTheSendSeamWhole() throws {
        let lines = try Self.run(scenarios: Self.longScenarios)
        #expect(lines.contains("long 300 true"), "\(lines)")
    }
}
