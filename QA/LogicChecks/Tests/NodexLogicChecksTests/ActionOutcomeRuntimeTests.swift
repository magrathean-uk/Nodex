import Foundation
import Testing

/// D46: what the user is told after the shell loses a command. Compiles the app's real PTYCommandRunner, SSHClient's
/// execute functions and executeWithStatus (cut by name from RealSSHExecutor.swift), SudoSession and
/// SSHRuntimePolicy, and for the power test the real AppViewModel.serverPowerAction (cut from
/// AppViewModel+Services.swift), against a fake remote shell that answers the runner's wrapped commands, stays
/// silent, or drops the connection after a command arrives. Only the shell and the direct channel are fakes.
struct ActionOutcomeRuntimeTests {
    static let executor = "Nodex/Services/SSH/Client/RealSSHExecutor.swift"
    static let abstractions = "Nodex/Services/SSH/Client/SSHAbstractions.swift"

    static let prelude = #"""
        import Foundation
        import NodexCore

        struct HostConfig: Sendable {
            var id = UUID()
            var username = "admin"
            var displayName = "test-host"
        }
        struct SSHServerID: Hashable, Sendable {
            let id: UUID
            init(_ server: HostConfig) { id = server.id }
        }
        enum HostKeyHoldCheck { static func verify() throws {} }

        /// What the remote shell does with a command line: answer with a status, never answer, or drop the
        /// connection (the shell's output ends) once the line has arrived.
        enum Reply: Sendable {
            case exit(Int, String)
            case silent
            case drop
        }

        /// The remote end of the PTY shell. Records every line the runner writes and answers each wrapped
        /// command with the runner's own begin and end markers.
        actor FakeShell {
            private(set) var received: [String] = []
            private var session: PTYShellSession?
            let script: @Sendable (String) -> Reply
            init(script: @escaping @Sendable (String) -> Reply) { self.script = script }

            func receive(_ text: String, on session: PTYShellSession) {
                received.append(text)
                self.session = session
                guard let begin = text.range(of: "__NODEX_BEGIN__") else { return }  // a password line
                let rest = text[begin.upperBound...]
                guard let end = rest.range(of: "__") else { return }
                let id = String(rest[..<end.lowerBound])
                switch script(text) {
                case .exit(let code, let output):
                    session.emit("__NODEX_BEGIN__\(id)__\n\(output)\n__NODEX_END__\(id)__:\(code)\n")
                case .silent:
                    break
                case .drop:
                    session.drop()
                }
            }

            func dropConnection() { session?.drop() }
            func sent(_ fragment: String) -> Int { received.filter { $0.contains(fragment) }.count }
        }

        /// Stands in for the NIO PTY channel: the runner reads `output` and writes with `send`.
        final class PTYShellSession: @unchecked Sendable {
            let output: AsyncStream<[UInt8]>
            private let continuation: AsyncStream<[UInt8]>.Continuation
            private let shell: FakeShell
            init(shell: FakeShell) {
                (output, continuation) = AsyncStream.makeStream()
                self.shell = shell
            }
            func send(_ text: String) async throws { await shell.receive(text, on: self) }
            func emit(_ text: String) { continuation.yield(Array(text.utf8)) }
            func drop() { continuation.finish() }
            func close() async { continuation.finish() }
        }

        /// SSHClient's collaborators outside the functions under test: one real PTYCommandRunner per channel over
        /// the fake shell, and a direct exec channel that answers and counts.
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            let shell: FakeShell
            private var runners: [CommandChannel: PTYCommandRunner] = [:]
            private(set) var directSends: [String] = []
            init(shell: FakeShell) { self.shell = shell }

            func runner(for server: HostConfig, channel: CommandChannel) async throws -> PTYCommandRunner {
                if let runner = runners[channel] { return runner }
                let shell = self.shell
                let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
                runners[channel] = runner
                return runner
            }
            func resetRunner(for server: HostConfig, channel: CommandChannel) async {
                guard let runner = runners.removeValue(forKey: channel) else { return }
                await runner.close()
            }
            func authFailureError(for server: HostConfig) -> SSHError? { nil }
            func resolveConnection(for server: HostConfig) async throws -> Int { 0 }
            func runDirectCommand(_ command: String, using connection: Int, timeout: TimeInterval) async throws -> String {
                directSends.append(command)
                return "direct-ok"
            }
            func runWithStatusFallback(on server: HostConfig, rawCommand: String, timeout: TimeInterval) async throws
                -> PTYCommandResult
            {
                directSends.append(rawCommand)
                return PTYCommandResult(output: "direct-ok", exitCode: 0)
            }
            func recordCommandMetric(label: String, started: Date, output: String?, error: Error?, fallbackUsed: Bool) {}
            func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String {
                directSends.append(rawCommand)
                return "direct-ok"
            }
        }
        extension SSHClient.CommandChannel {
            var metricLabel: String { "\(self)" }
        }

        func describe(_ error: Error?) -> String {
            guard let error else { return "ok" }
            let text = error.localizedDescription
            if text.contains("Outcome unknown") { return "outcome-unknown" }
            if text.contains("Not sent") { return "not-sent" }
            if text.contains("sudo -v failed") { return "sudo-rejected" }
            return "other:\(text)"
        }

        /// Waits until the fake shell has received a line containing `fragment`.
        func waitUntilSent(_ shell: FakeShell, _ fragment: String) async {
            var tries = 0
            while await shell.sent(fragment) == 0, tries < 200 {
                tries += 1
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        """#

    static func program(extra: String, scenarios: String) throws -> String {
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: abstractions)
        let channel = try ConnectionLifecycleRuntimeTests.declaration(
            "extension SSHClient.CommandChannel {", in: abstractions)
        let members =
            try CommandFallbackRuntimeTests.declarations(
                "func execute(\n        on server: HostConfig,\n        rawCommand: String,", in: executor)
            + CommandFallbackRuntimeTests.declarations(
                "func execute(\n        on server: HostConfig,\n        plan: RemoteCommandPlan,", in: executor)
            + [ConnectionLifecycleRuntimeTests.declaration("func executeWithStatus(", in: executor)]
        return prelude + error + "\n" + channel + "\n\nextension SSHClient {\n" + members.joined(separator: "\n\n")
            + "\n}\n" + extra + scenarios
    }

    static func run(extra: String = "", scenarios: String) throws -> [String] {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Services/SSH/Client/SSHRuntimePolicy.swift",
                "Nodex/Services/SSH/PTY/PTYCommandRunner.swift",
            ],
            program: try program(extra: extra, scenarios: scenarios),
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static func expect(_ lines: [String], _ expected: [String]) {
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// One command is in flight on the shell (written, no answer yet) and a second waits in the runner's queue
    /// behind it when the shell closes.
    static let queueScenarios = #"""
        func queued(_ label: String, active: RemoteCommandPlan, queued: RemoteCommandPlan) async {
            let shell = FakeShell { $0.contains(active.rawCommand) ? .silent : .exit(0, "shell-ok") }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            let first = Task { try await client.execute(on: host, plan: active) }
            await waitUntilSent(shell, active.rawCommand)
            let second = Task { try await client.execute(on: host, plan: queued) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            await shell.dropConnection()
            let firstResult: String
            do { firstResult = "ok:" + (try await first.value) } catch { firstResult = describe(error) }
            let secondResult: String
            do { secondResult = "ok:" + (try await second.value) } catch { secondResult = describe(error) }
            let queuedSent = await shell.sent(queued.rawCommand)
            let direct = await client.directSends.count
            print("\(label) active=\(firstResult) queued=\(secondResult) queuedSent=\(queuedSent) direct=\(direct)")
        }

        let poll = RemoteCommandPlan.shell("docker stats --no-stream", timeout: 15, readOnly: true)
        let restart = RemoteCommandPlan.shell("systemctl restart nginx", timeout: 30)
        let kill = RemoteCommandPlan.shell("kill -TERM 4242", timeout: 15)
        let load = RemoteCommandPlan.shell("cat /proc/loadavg", timeout: 10, readOnly: true)
        await queued("poll-then-kill", active: poll, queued: kill)
        await queued("restart-then-kill", active: restart, queued: kill)
        await queued("restart-then-poll", active: restart, queued: load)
        """#

    /// D46 medium 7: only the command in flight when the shell closes has an unknown outcome. A command still in
    /// the runner's queue was never written: it fails as not sent (a read-only one may still use the direct
    /// channel), so a queued kill is never reported as possibly run.
    @Test(.timeLimit(.minutes(5)))
    func queuedCommandsReportNotSent() throws {
        Self.expect(try Self.run(scenarios: Self.queueScenarios), [
            "poll-then-kill active=ok:direct-ok queued=not-sent queuedSent=0 direct=1",
            "restart-then-kill active=outcome-unknown queued=not-sent queuedSent=0 direct=0",
            "restart-then-poll active=outcome-unknown queued=ok:direct-ok queuedSent=0 direct=1",
        ])
    }

    static let viewModel = #"""
        enum QuickActionResult: Sendable {
            case success(String)
            case failure(String)
        }

        /// The members serverPowerAction uses; everything it decides is its own code.
        @MainActor
        final class AppViewModel {
            enum HapticEvent { case selection, light, medium, heavy, success, warning, error }
            let sshClient: SSHClient
            var hostConfig = HostConfig()
            var isDemoMode = false
            var transcript: [ActionTranscriptEntry] = []
            var disconnects = 0
            init(sshClient: SSHClient) { self.sshClient = sshClient }
            func triggerHaptic(_ event: HapticEvent) {}
            func appendActionTranscript(_ entry: ActionTranscriptEntry) { transcript.append(entry) }
            func requireAuthorizedRemoteAction(_ action: RemoteAction) throws {}
            func disconnect() { disconnects += 1 }
        }

        """#

    static let powerScenarios = #"""
        /// The sudo ticket probe, the password priming and the power command itself, each answered per scenario.
        func power(
            _ label: String, _ action: ServerPowerAction, probe: Int, prime: Int = 0, command: Reply
        ) async -> String {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return .exit(prime, prime == 0 ? "" : "Sorry, try again.") }
                if line.contains("sudo -n true") { return .exit(probe, probe == 0 ? "" : "sudo: a password is required") }
                if line.contains(action.command) { return command }
                return .exit(0, "")
            }
            let vm = await AppViewModel(sshClient: SSHClient(shell: shell))
            let result = await vm.serverPowerAction(action, sudoPassword: "pw")
            let shown: String
            switch result {
            case .success(let message): shown = "tick:\(message)"
            case .failure(let message): shown = describe(SSHError.commandFailed(message))
            }
            let sent = await shell.sent(action.command)
            let entries = await vm.transcript
            let transcript = entries.last.map { "\($0.outcome)" } ?? "none"
            let disconnected = await vm.disconnects > 0
            return "\(label) sent=\(sent) shown=\(shown) transcript=\(transcript) disconnected=\(disconnected)"
        }

        async let dropped = power("reboot-dropped", .reboot, probe: 1, command: .drop)
        async let poweroffDropped = power("poweroff-dropped", .poweroff, probe: 0, command: .drop)
        async let rejected = power("reboot-sudo-rejected", .reboot, probe: 1, prime: 1, command: .drop)
        async let timedOut = power("shutdown-timeout", .shutdown, probe: 0, command: .silent)
        async let returned = power("reboot-returned", .reboot, probe: 0, command: .exit(0, ""))
        for line in await [dropped, poweroffDropped, rejected, timedOut, returned] { print(line) }
        """#

    /// D46 blocker 4: a power action shows "initiated" when its command went out and the connection then
    /// dropped (or the command returned). A rejected sudo password is an error and the command is never sent;
    /// a command whose answer timed out shows the outcome-unknown message, never a tick.
    @Test(.timeLimit(.minutes(5)))
    func powerActionsReportWhatHappened() throws {
        let models = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ServerPowerAction: String, CaseIterable, Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let handler = try ConnectionLifecycleRuntimeTests.declaration(
            "func serverPowerAction(", in: "Nodex/App/AppViewModel+Services.swift")
        let extra = Self.viewModel + models + "\n\nextension AppViewModel {\n" + handler + "\n}\n"
        Self.expect(try Self.run(extra: extra, scenarios: Self.powerScenarios), [
            "reboot-dropped sent=1 shown=tick:Reboot initiated (disconnected) transcript=success disconnected=true",
            "poweroff-dropped sent=1 shown=tick:Power Off initiated (disconnected) transcript=success disconnected=true",
            "reboot-sudo-rejected sent=0 shown=sudo-rejected transcript=failure disconnected=false",
            "shutdown-timeout sent=1 shown=outcome-unknown transcript=failure disconnected=false",
            "reboot-returned sent=1 shown=tick:Reboot initiated transcript=success disconnected=true",
        ])
    }
}
