import Foundation
import Testing

/// Issue #22 (D51): a snippet's mode decides how it reaches the tmux workspace. Compiles the app's real
/// SettingsState.runSnippet, AppViewModel.sendToTmuxWorkspace and tmuxSessionName (cut by name) and the real
/// TmuxWorkspacePolicy (cut by name from SSHRuntimePolicy.swift), against a fake SSH client that records every command written to the workspace.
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
        enum QuickActionResult: Sendable {
            case success(String)
            case failure(String)
        }

        /// Records what reaches the tmux send seam: the literal text typed, and an ENTER when Enter was pressed.
        actor SSHClient {
            enum CommandChannel { case ops }
            private(set) var sent: [String] = []
            func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval, channel: CommandChannel) async throws -> String {
                if rawCommand.hasSuffix(" Enter") {
                    sent.append("ENTER")
                } else if let literal = rawCommand.range(of: " -l -- ") {
                    sent.append("TEXT:" + rawCommand[literal.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "'")))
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
            func triggerHaptic(_ event: HapticEvent) {}
            func requireAuthorizedRemoteAction(_ action: RemoteAction) throws {}
        }

        @MainActor
        final class SettingsState {
            let viewModel: AppViewModel
            init(viewModel: AppViewModel) { self.viewModel = viewModel }
        }

        """#

    static func run(scenarios: String) throws -> [String] {
        let send = try ConnectionLifecycleRuntimeTests.declaration("func sendToTmuxWorkspace(", in: helpers)
        let session = try ConnectionLifecycleRuntimeTests.declaration("func tmuxSessionName(", in: helpers)
        let snippet = try ConnectionLifecycleRuntimeTests.declaration("func runSnippet(", in: settingsState)
        let policy = try ConnectionLifecycleRuntimeTests.declaration(
            "enum TmuxWorkspacePolicy {", in: "Nodex/Services/SSH/Client/SSHRuntimePolicy.swift")
        let program =
            prelude + policy + "\n\nextension AppViewModel {\n" + send + "\n\n" + session + "\n}\n\nextension SettingsState {\n"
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
}
