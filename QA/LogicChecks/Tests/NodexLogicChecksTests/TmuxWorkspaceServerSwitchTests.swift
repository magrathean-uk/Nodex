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
                     "sendToTmuxWorkspace(command, expectedServerID: serverID)",
                     "toggleWorkspace(enabled: !server.tmuxEnabled, on: server.id)",
                     "setTmuxWorkspaceEnabled(enabled, expectedServerID: serverID)"] {
            #expect(source.contains(call), "\(call)")
        }
    }

    /// The workspace screen around its real Enable and Disable button and the real functions behind it.
    static func workspaceScreen() throws -> String {
        let view = "Nodex/UI/Screens/Settings/Tools/TmuxWorkspaceView.swift"
        let functions = try ["func toggleWorkspace(", "func runAction(", "func resultForShownServer("]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: view) }.joined(separator: "\n\n")
        let button = try ConnectionLifecycleRuntimeTests.declaration("Button(server.tmuxEnabled", in: view)
        return """

            @MainActor func Button(_ title: String, action: () -> Void) { action() }

            @MainActor
            final class WorkspaceScreen {
                let settings: SettingsState
                var status: ToolStatusMessage?
                var isWorking = false
                var serverGeneration = 0
                var isReachable = true
                var captures = 0
                init(settings: SettingsState) { self.settings = settings }
                func capture(automatic: Bool) async { captures += 1 }
                /// A tap on the button of the row that shows `server`.
                func tapToggle(_ server: HostConfig) {
            \(button)
                }

            """ + functions + "\n}\n"
    }

    static let toggleScenarios = #"""
        /// Two servers with the same setting, A selected. Taps the button of A's row, runs `then` before the task of
        /// the tap can start, and prints both settings, the rows saved, the servers probed and sent to, and the live
        /// capabilities.
        @MainActor func toggle(
            _ label: String, enabled: Bool, before: (AppViewModel) -> Void = { _ in },
            then: @escaping (AppViewModel, UUID) -> Void = { _, _ in }, duringCheck: Bool = false
        ) async {
            let vm = AppViewModel()
            let a = HostConfig(tmuxEnabled: enabled), b = HostConfig(tmuxEnabled: enabled)
            // B comes first, so that it is also the active one when the selection is cleared.
            vm.servers = [b, a]
            vm.selectedServerID = a.id
            before(vm)
            let screen = WorkspaceScreen(settings: SettingsState(viewModel: vm))
            func name(_ id: UUID) -> String { id == a.id ? "A" : id == b.id ? "B" : "?" }
            if duringCheck {
                // Awaited to its end, because a result for a server that is no longer shown sets no status.
                vm.monitoringService.duringCheck = { then(vm, b.id) }
                await screen.toggleWorkspace(enabled: !enabled, on: a.id)
            } else {
                screen.tapToggle(vm.hostConfig)
                then(vm, b.id)
                await waitUntil("\(label) has a result") { screen.status != nil }
            }
            let hosts = await vm.sshClient.hosts
            print(
                label, "A=\(vm.servers[1].tmuxEnabled) B=\(vm.servers[0].tmuxEnabled)",
                "saved=\(vm.saves.map(name)) probed=\(vm.monitoringService.probed.map(name)) sent=\(hosts.map(name))",
                "live=\(vm.capabilities != nil) failed=\(screen.status.map { "\($0.isFailure)" } ?? "none")")
        }
        await toggle("disable", enabled: true)
        await toggle("disable-switched", enabled: true, then: { $0.selectedServerID = $1 })
        await toggle("disable-unselected", enabled: true, then: { vm, _ in vm.selectedServerID = nil })
        await toggle("enable", enabled: false)
        await toggle("enable-switched", enabled: false, then: { $0.selectedServerID = $1 })
        await toggle("enable-unselected", enabled: false, then: { vm, _ in vm.selectedServerID = nil })
        await toggle("enable-switched-during", enabled: false, then: { $0.selectedServerID = $1 }, duringCheck: true)
        await toggle(
            "enable-disconnected-during", enabled: false, then: { vm, _ in vm.connectionState = .disconnected },
            duringCheck: true)
        await toggle("demo", enabled: true, before: { $0.isDemoMode = true })
        await toggle("demo-switched", enabled: true, before: { $0.isDemoMode = true }, then: { $0.selectedServerID = $1 })
        await toggle("disconnected", enabled: true, before: { $0.connectionState = .disconnected })
        """#

    /// Issue #211: Enable and Disable belong to the row that was tapped. The task of the tap starts later, and a
    /// switch before that must change neither server. A switch or a disconnect during the check sends nothing more.
    @Test(.timeLimit(.minutes(5)))
    func aToggleChangesOnlyTheServerWhoseRowWasTapped() throws {
        let lines = try SnippetModeRuntimeTests.run(scenarios: Self.workspaceScreen() + Self.toggleScenarios)
        let nothing = "saved=[] probed=[] sent=[] live=false"
        for expected in [
            #"disable A=false B=true saved=["A"] probed=[] sent=[] live=false failed=false"#,
            "disable-switched A=true B=true \(nothing) failed=true",
            "disable-unselected A=true B=true \(nothing) failed=true",
            #"enable A=true B=false saved=["A"] probed=["A"] sent=["A"] live=true failed=false"#,
            "enable-switched A=false B=false \(nothing) failed=true",
            "enable-unselected A=false B=false \(nothing) failed=true",
            #"enable-switched-during A=false B=false saved=[] probed=["A"] sent=[] live=false failed=none"#,
            #"enable-disconnected-during A=false B=false saved=[] probed=["A"] sent=[] live=false failed=true"#,
            #"demo A=false B=true saved=["A"] probed=[] sent=[] live=false failed=false"#,
            "demo-switched A=true B=true \(nothing) failed=true",
            "disconnected A=true B=true \(nothing) failed=true",
        ] {
            #expect(lines.contains(expected), "\(expected) not in \(lines)")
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
