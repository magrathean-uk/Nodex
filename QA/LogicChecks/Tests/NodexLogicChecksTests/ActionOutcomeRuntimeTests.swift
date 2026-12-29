import Foundation
import Testing

/// D46: what the user is told after the shell loses a command. Compiles the app's real PTYCommandRunner, SSHClient's
/// execute functions and executeWithStatus (cut by name from RealSSHExecutor.swift), SudoSession and
/// SSHRuntimePolicy, and for the power test the real AppViewModel.serverPowerAction (cut from
/// AppViewModel+ServiceActions.swift), against a fake remote shell that answers the runner's wrapped commands, stays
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
            var passwordlessSudo = false
            var sudoKeychainID: String?
        }
        struct SSHServerID: Hashable, Sendable {
            let id: UUID
            init(_ server: HostConfig) { id = server.id }
        }
        enum HostKeyHoldCheck { static func verify() throws {} }

        /// What the remote shell does with a command line: answer with a status, never answer, or drop the
        /// connection (the shell's output ends) shortly after the line has arrived, as a host going down does.
        enum Reply: Sendable {
            case exit(Int, String)
            case silent
            case drop
            case fault
            /// Output arrives, but the command never ends (sudo printing "Sorry, try again." and reading on).
            case partial(String)
            /// The end marker arrives, and behind it a line that never ends.
            case endless(String)
            /// The command succeeds, but its answer arrives a moment later (a window for the user to switch server).
            case exitLater(Int, String)
        }

        /// The remote end of the PTY shell. Records every line the runner writes and answers each wrapped
        /// command with the runner's own begin and end markers.
        actor FakeShell {
            private(set) var received: [String] = []
            /// Weak, because the session holds the shell. The runner owns the session while it is open.
            private weak var session: PTYShellSession?
            private var lostWrite: String?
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
                case .partial(let output):
                    session.emit("__NODEX_BEGIN__\(id)__\n\(output)\n")
                case .endless(let output):
                    session.emit("__NODEX_BEGIN__\(id)__\nout\n__NODEX_END__\(id)__:\(output)")
                case .exitLater(let code, let output):
                    Task {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        session.emit("__NODEX_BEGIN__\(id)__\n\(output)\n__NODEX_END__\(id)__:\(code)\n")
                    }
                case .drop:
                    // The host goes down a moment after the line arrived, when its write has long completed.
                    Task {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        session.drop()
                    }
                case .fault:
                    Task {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        session.fault()
                    }
                }
            }

            /// The connection closes while a line containing `fragment` is still being written: it never arrives.
            func loseWrite(of fragment: String) { lostWrite = fragment }
            func losesWrite(_ text: String) -> Bool { lostWrite.map { text.contains($0) } ?? false }
            func dropConnection() { session?.drop() }
            func sent(_ fragment: String) -> Int { received.filter { $0.contains(fragment) }.count }
        }

        struct WriteFailed: Error {}

        /// Stands in for the NIO PTY channel: the runner reads `output` and writes with `send`.
        final class PTYShellSession: @unchecked Sendable {
            let output: AsyncStream<[UInt8]>
            private let continuation: AsyncStream<[UInt8]>.Continuation
            private let shell: FakeShell
            init(shell: FakeShell) {
                (output, continuation) = AsyncStream.makeStream()
                self.shell = shell
            }
            func send(_ text: String) async throws {
                if await shell.losesWrite(text) {
                    // The connection closes under the pending write, which fails a moment later.
                    drop()
                    try await Task.sleep(nanoseconds: 150_000_000)
                    throw WriteFailed()
                }
                await shell.receive(text, on: self)
            }
            func emit(_ text: String) { continuation.yield(Array(text.utf8)) }
            func drop() { continuation.finish() }
            func didRead(_ chunk: [UInt8]) {}
            /// Nodex itself ends the connection, after a packet that does not belong there.
            func fault() { wasEndedByNodex = true; continuation.finish() }
            private(set) var wasEndedByNodex = false
            func close() async { continuation.finish() }
        }

        /// SSHClient's collaborators outside the functions under test: one real PTYCommandRunner per channel over
        /// the fake shell, and a direct exec channel that answers and counts.
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            let shell: FakeShell
            let sudoSessions: SudoSessionCache
            var shellRunners: [SSHServerID: [CommandChannel: PTYCommandRunner]] = [:]
            private(set) var directSends: [String] = []
            private var directFailures: [Error] = []
            init(shell: FakeShell, sudoSessions: SudoSessionCache = SudoSessionCache()) {
                self.shell = shell
                self.sudoSessions = sudoSessions
            }
            /// The next direct attempt fails with `error` (it times out, say).
            func failNextDirect(with error: Error) { directFailures.append(error) }

            func runner(for server: HostConfig, channel: CommandChannel) async throws -> PTYCommandRunner {
                if let runner = shellRunners[SSHServerID(server)]?[channel] { return runner }
                let shell = self.shell
                let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
                shellRunners[SSHServerID(server), default: [:]][channel] = runner
                return runner
            }
            /// As SSHClient.resetRunner, for the caller whose command the runner lost.
            func resetRunner(_ failed: PTYCommandRunner, for server: HostConfig, channel: CommandChannel) async {
                guard shellRunners[SSHServerID(server)]?[channel] === failed else { return }
                shellRunners[SSHServerID(server)]?[channel] = nil
                await failed.retire()
            }
            /// A disconnect: the shell closes under whatever runs on it.
            func resetRunner(for server: HostConfig, channel: CommandChannel) async {
                guard let runner = shellRunners[SSHServerID(server)]?.removeValue(forKey: channel) else { return }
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
                if !directFailures.isEmpty { throw directFailures.removeFirst() }
                return PTYCommandResult(output: "direct-ok", exitCode: 0)
            }
            func recordCommandMetric(for server: HostConfig, label: String, started: Date, output: String?, error: Error?, fallbackUsed: Bool) {}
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
            if text.contains("Wrong sudo password") { return "wrong-sudo-password" }
            if text.contains("not allowed to use sudo") { return "not-in-sudoers" }
            if text.contains("sudo is not available") { return "sudo-unavailable" }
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
            + [ConnectionLifecycleRuntimeTests.declaration("func getCachedSudoPassword(", in: executor)]
            + [ConnectionLifecycleRuntimeTests.declaration("func clearCachedSudoPassword(", in: executor)]
            + [ConnectionLifecycleRuntimeTests.declaration("func sudoRejected(", in: executor)]
            + [ConnectionLifecycleRuntimeTests.declaration("func primeSudoTicket(", in: executor)]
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

    @Test(.timeLimit(.minutes(5)))
    func servicesSurviveShellIntegrationControls() throws {
        let scenarios = #"""
            struct Unit: Decodable { let unit: String; let active: String }
            let json = "[{\"unit\":\"nodex-smoke.service\",\"active\":\"active\"}]"
            for terminator in ["\u{1B}\\", "\u{07}"] {
                let shell = FakeShell { _ in
                    let control = "\u{1B}]3008;start=test" + terminator
                    return .exit(0, "\(control)[SERVICES]\n\(control)\(json)\n[SERVICES_FAILED]\n[]")
                }
                let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
                let output = try await runner.run(command: "systemctl list-units", timeout: 5)
                let sections = SectionedOutputParser.split(output)
                let data = (sections["SERVICES"] ?? "").data(using: .utf8)!
                let units = (try? JSONDecoder().decode([Unit].self, from: data)) ?? []
                print("fixture=\(units.contains { $0.unit == "nodex-smoke.service" && $0.active == "active" })")
                await runner.close()
            }
            """#
        let output = try Self.run(scenarios: scenarios)
        #expect(output == ["fixture=true", "fixture=true"])
    }

    static let sessionReleaseScenarios = #"""
        let shell = FakeShell { _ in .exit(0, "alpha") }
        nonisolated(unsafe) weak var opened: PTYShellSession?
        let runner = PTYCommandRunner {
            let session = PTYShellSession(shell: shell)
            opened = session
            return session
        }
        /// The runner's output task lets go of a closed session a moment later.
        func isReleased() async -> Bool {
            var tries = 0
            while opened != nil, tries < 200 {
                tries += 1
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return opened == nil
        }
        _ = try await runner.run(command: "hostname", timeout: 5)
        print("open=\(opened != nil)")
        await runner.close()
        print("closed released=\(await isReleased())")
        _ = try await runner.run(command: "hostname", timeout: 5)
        print("reopened=\(opened != nil)")
        await shell.dropConnection()
        print("dropped released=\(await isReleased())")
        """#

    /// The fake shell does not keep a session alive, or each one would stay until the test program ends. While the
    /// session is open the shell still reaches it, so a dropped connection ends it.
    @Test(.timeLimit(.minutes(5)))
    func theFakeShellReleasesAClosedSession() throws {
        Self.expect(try Self.run(scenarios: Self.sessionReleaseScenarios), [
            "open=true", "closed released=true", "reopened=true", "dropped released=true",
        ])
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

    static let neighbourScenarios = #"""
        let shell = FakeShell { line in
            if line.contains("restart web") { return .silent }
            if line.contains("restart mail") { return .exitLater(0, "restarted") }
            return .exit(0, "")
        }
        let client = SSHClient(shell: shell)
        let host = HostConfig()
        let first = Task { try await client.execute(on: host, plan: .shell("systemctl restart web", timeout: 0.5)) }
        await waitUntilSent(shell, "restart web")
        let second = Task { try await client.execute(on: host, plan: .shell("systemctl restart mail", timeout: 5)) }
        let firstResult: String
        do { firstResult = "ok:" + (try await first.value) } catch { firstResult = describe(error) }
        let secondResult: String
        do { secondResult = try await second.value.contains("restarted") ? "ok" : "no output" } catch { secondResult = describe(error) }
        print("first=\(firstResult) second=\(secondResult) secondSent=\(await shell.sent("restart mail"))")
        """#

    /// A command that times out resets the runner it ran on. Another action that was waiting on the same runner
    /// still runs to its end and reports its own result.
    @Test(.timeLimit(.minutes(5)))
    func resettingALostRunnerLeavesTheNextActionAlone() throws {
        Self.expect(try Self.run(scenarios: Self.neighbourScenarios), [
            "first=outcome-unknown second=ok secondSent=1",
        ])
    }

    /// The app's result type with its reading of an error.
    static func quickActionResult() throws -> String {
        try ConnectionLifecycleRuntimeTests.declaration(
            "enum QuickActionResult: Sendable {", in: "Nodex/Models/Models.swift") + "\n\n"
            + ConnectionLifecycleRuntimeTests.declaration(
                "extension QuickActionResult {", in: "Nodex/App/AppViewModel+ServiceActions.swift") + "\n\n"
    }

    static let viewModel = #"""
        /// The members serverPowerAction uses; everything it decides is its own code.
        @MainActor
        final class AppViewModel {
            enum HapticEvent { case selection, light, medium, heavy, success, warning, error }
            let sshClient: SSHClient
            var hostConfig = HostConfig()
            var isDemoMode = false
            var transcript: [ActionTranscriptEntry] = []
            var runningActions = RunningActions()
            var disconnects = 0
            func applySimulatedServiceState<A>(_ serviceName: String, action: A) {}
            init(sshClient: SSHClient) { self.sshClient = sshClient }
            func triggerHaptic(_ event: HapticEvent) {}
            func appendActionTranscript(_ entry: ActionTranscriptEntry) { transcript.append(entry) }
            func disconnect() { disconnects += 1 }
        }

        """#

    static let powerScenarios = #"""
        /// The sudo ticket probe, the password priming and the power command itself, each answered per scenario.
        /// `writeLost`: the connection closes while the power command is being written. `resetWhenSent`: Nodex
        /// itself closes the shell (a disconnect or runner reset) while the command awaits its result.
        func power(
            _ label: String, _ action: ServerPowerAction, probe: Int, prime: Int = 0, command: Reply,
            writeLost: Bool = false, resetWhenSent: Bool = false, expectOther: Bool = false,
            switchWhileRunning: Bool = false
        ) async -> String {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return .exit(prime, prime == 0 ? "" : "Sorry, try again.") }
                if line.contains("sudo -n true") { return .exit(probe, probe == 0 ? "" : "sudo: a password is required") }
                if line.contains(action.command) { return command }
                return .exit(0, "")
            }
            if writeLost { await shell.loseWrite(of: action.command) }
            let client = SSHClient(shell: shell)
            let vm = await AppViewModel(sshClient: client)
            let host = await vm.hostConfig
            let expected = expectOther ? UUID() : host.id
            let task = Task { await vm.serverPowerAction(action, expectedServerID: expected, sudoPassword: "pw") }
            if resetWhenSent {
                await waitUntilSent(shell, action.command)
                await client.resetRunner(for: host, channel: .ops)
            }
            if switchWhileRunning {
                // Issue #26 item 23: the user opens another server while the command is still running.
                await waitUntilSent(shell, action.command)
                await MainActor.run { vm.hostConfig = HostConfig() }
            }
            let result = await task.value
            let shown: String
            switch result {
            case .success(let message): shown = "tick:\(message)"
            case .failure(let message), .unknown(let message), .sudoRefused(_, let message):
                shown = describe(SSHError.commandFailed(message))
            }
            let sent = await shell.sent(action.command)
            let entries = await vm.transcript
            let transcript = entries.last.map { "\($0.outcome)" } ?? "none"
            let disconnected = await vm.disconnects > 0
            return "\(label) sent=\(sent) shown=\(shown) transcript=\(transcript) disconnected=\(disconnected)"
        }

        async let dropped = power("reboot-dropped", .reboot, probe: 1, command: .drop)
        async let poweroffDropped = power("poweroff-dropped", .poweroff, probe: 0, command: .drop)
        async let faulted = power("reboot-fault", .reboot, probe: 0, command: .fault)
        async let rejected = power("reboot-sudo-rejected", .reboot, probe: 1, prime: 1, command: .drop)
        async let timedOut = power("shutdown-timeout", .shutdown, probe: 0, command: .silent)
        async let returned = power("reboot-returned", .reboot, probe: 0, command: .exit(0, ""))
        async let poweroffReturned = power("poweroff-returned", .poweroff, probe: 0, command: .exit(0, ""))
        async let writePending = power("poweroff-write-pending", .poweroff, probe: 0, command: .exit(0, ""), writeLost: true)
        async let localReset = power("poweroff-local-reset", .poweroff, probe: 0, command: .silent, resetWhenSent: true)
        async let otherServer = power("reboot-other-server", .reboot, probe: 0, command: .exit(0, ""), expectOther: true)
        async let switchedReturn = power("reboot-returned-after-switch", .reboot, probe: 0, command: .exitLater(0, ""), switchWhileRunning: true)
        async let switchedDrop = power("reboot-dropped-after-switch", .reboot, probe: 0, command: .drop, switchWhileRunning: true)
        for line in await [dropped, poweroffDropped, faulted, rejected, timedOut, returned, poweroffReturned, writePending, localReset, otherServer, switchedReturn, switchedDrop] { print(line) }
        """#

    /// D46 blocker 4, D48 blocker 1: a power action shows "initiated" when its command's write completed and the
    /// connection then dropped (or the command returned). A rejected sudo password is an error and the command is
    /// never sent; a command whose answer timed out, whose write the connection closed under, or whose shell Nodex
    /// itself closed shows the outcome-unknown message, never a tick.
    @Test(.timeLimit(.minutes(5)))
    func powerActionsReportWhatHappened() throws {
        let models = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ServerPowerAction: String, CaseIterable, Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let handler = try ConnectionLifecycleRuntimeTests.declaration(
            "func serverPowerAction(", in: "Nodex/App/AppViewModel+ServiceActions.swift")
        let extra = try Self.quickActionResult() + Self.viewModel + models
            + "\n\nextension AppViewModel {\n" + handler + "\n}\n"
        Self.expect(try Self.run(extra: extra, scenarios: Self.powerScenarios), [
            "reboot-dropped sent=1 shown=tick:Reboot initiated (disconnected) transcript=success disconnected=true",
            "poweroff-dropped sent=1 shown=tick:Power Off initiated (disconnected) transcript=success disconnected=true",
            // Nodex hung up after a protocol error, which says nothing about the server.
            "reboot-fault sent=1 shown=outcome-unknown transcript=unknown disconnected=false",
            "reboot-sudo-rejected sent=0 shown=wrong-sudo-password transcript=failure disconnected=false",
            "shutdown-timeout sent=1 shown=outcome-unknown transcript=unknown disconnected=false",
            "reboot-returned sent=1 shown=tick:Reboot initiated transcript=success disconnected=true",
            // Every accepted power action ends the session: the server is going away on purpose.
            "poweroff-returned sent=1 shown=tick:Power Off initiated transcript=success disconnected=true",
            "poweroff-write-pending sent=0 shown=outcome-unknown transcript=unknown disconnected=false",
            "poweroff-local-reset sent=1 shown=outcome-unknown transcript=unknown disconnected=false",
            // D55: the confirmation named another server than the active one.
            "reboot-other-server sent=0 shown=other:SSH command failed: The active server changed. Nothing was sent. transcript=none disconnected=false",
            // Issue #26 item 23 (D80): the command was sent on A and the user switched to B while it ran, so B stays connected.
            "reboot-returned-after-switch sent=1 shown=tick:Reboot initiated transcript=success disconnected=false",
            "reboot-dropped-after-switch sent=1 shown=tick:Reboot initiated (disconnected) transcript=success disconnected=false",
        ])
    }

    static let serviceScenarios = #"""
        /// manageService on the confirmed server and on another one. `root`: a root login, which has no sudo password.
        func guarded(
            _ label: String, expectOther: Bool = false, root: Bool = false, probe: Int = 0,
            prime: Reply = .exit(0, ""), reply: Reply = .exit(0, "")
        ) async -> String {
            let command = "systemctl stop"
            let password = root ? "" : "pw"
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return prime }
                if line.contains("sudo -n true") { return .exit(probe, probe == 0 ? "" : "sudo: a password is required") }
                if line.contains(command) { return reply }
                return .exit(0, "")
            }
            let vm = await AppViewModel(sshClient: SSHClient(shell: shell))
            if root { await MainActor.run { vm.hostConfig.username = "root" } }
            let expected = expectOther ? UUID() : await vm.hostConfig.id
            let result = await vm.manageService("nginx.service", action: .stop, expectedServerID: expected, sudoPassword: password)
            let sent = await shell.sent(command)
            let entry = await vm.transcript.last
            let transcript = entry.map { "\($0.outcome)" } ?? "none"
            let line = "\(label) sent=\(sent) shown=\(shown(result)) transcript=\(transcript)"
            guard root else { return line }
            let sudoLines = await shell.sent("sudo")
            return line + " sudo=\(sudoLines)"
        }

        func shown(_ result: QuickActionResult) -> String {
            switch result {
            case .success(let message): return "tick:\(message)"
            case .failure(let message): return "fail:\(message)"
            case .unknown: return "unknown"
            case .sudoRefused(let failure, _): return "sudo:\(failure)"
            }
        }

        /// Status asks a question: every state is an answer, an error message is not. An unusable name sends nothing.
        func status(_ label: String, name: String = "nginx.service", answer: String) async -> String {
            let shell = FakeShell { _ in .exit(0, answer) }
            let vm = await AppViewModel(sshClient: SSHClient(shell: shell))
            let expected = await vm.hostConfig.id
            let result = await vm.manageService(name, action: .status, expectedServerID: expected, sudoPassword: nil)
            return "\(label) sent=\(await shell.sent("is-active")) shown=\(shown(result))"
        }

        async let s1 = status("status-stopped", answer: "inactive")
        async let s2 = status("status-no-bus", answer: "Failed to connect to bus")
        async let s3 = status("status-bad-name", name: "nginx; reboot", answer: "active")
        for line in await [s1, s2, s3] { print(line) }

        async let a = guarded("service-confirmed-server")
        async let b = guarded("service-other-server", expectOther: true)
        for line in await [a, b] { print(line) }

        async let lost = guarded("service-lost", reply: .drop)
        async let rejected = guarded("service-wrong-password", probe: 1, prime: .exit(1, "Sorry, try again."))
        async let refused = guarded(
            "service-not-in-sudoers", probe: 1, prime: .exit(1, "bob is not in the sudoers file."))
        // A minimal server without sudo: a probe would fail, so nothing may ask it.
        async let root = guarded("service-root-login", root: true, probe: 127)
        for line in await [lost, rejected, refused, root] { print(line) }
        """#

    /// Issue #26 item 33 (D87): a confirmed service action runs only on the server the user
    /// confirmed it for; a server mismatch at entry sends nothing. A status check reports the state it was told.
    /// A lost answer is unknown, not a failure; a refusal by sudo keeps its reason; a root login never meets sudo.
    @Test(.timeLimit(.minutes(5)))
    func serviceActionsRunOnlyOnTheConfirmedServer() throws {
        let models = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ServiceAction: String, CaseIterable, Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let manage = try ConnectionLifecycleRuntimeTests.declaration(
            "func manageService(", in: "Nodex/App/AppViewModel+ServiceActions.swift")
        let extra = try Self.quickActionResult() + Self.viewModel + models
            + "\n\nextension AppViewModel {\n" + manage + "\n}\n"
        let refusal = "fail:The active server changed. Nothing was sent."
        Self.expect(try Self.run(extra: extra, scenarios: Self.serviceScenarios), [
            "service-confirmed-server sent=1 shown=tick:Done transcript=success",
            "service-other-server sent=0 shown=\(refusal) transcript=none",
            "service-lost sent=1 shown=unknown transcript=unknown",
            "service-wrong-password sent=0 shown=sudo:wrongPassword transcript=failure",
            "service-not-in-sudoers sent=0 shown=sudo:notInSudoers transcript=failure",
            "service-root-login sent=1 shown=tick:Done transcript=success sudo=0",
            "status-stopped sent=1 shown=tick:inactive",
            "status-no-bus sent=1 shown=fail:SSH command failed: Failed to connect to bus",
            "status-bad-name sent=0 shown=fail:Nothing was sent: systemd unit contains unsupported characters.",
        ])
    }

    static let dockerViewModel = #"""
        struct ServerSaid: LocalizedError {
            var errorDescription: String? { "Error response from daemon: No such container" }
        }

        actor DockerMonitoring {
            private(set) var sent: [String] = []
            let outcome: Result<String, Error>
            init(outcome: Result<String, Error>) { self.outcome = outcome }
            func performDockerAction(
                host: HostConfig, action: DockerCommandAction, containerID: String, access: ContainerAccess
            ) async throws -> String {
                sent.append("\(action.rawValue) \(containerID)")
                return try outcome.get()
            }
        }

        /// Minimal view model for exercising the app's Docker action handler.
        @MainActor
        final class AppViewModel {
            enum HapticEvent { case selection, light, medium, heavy, success, warning, error }
            var hostConfig = HostConfig()
            var isDemoMode = false
            var connectionState: ConnectionState = .connected
            let monitoringService: DockerMonitoring
            var transcript: [ActionTranscriptEntry] = []
            var runningActions = RunningActions()
            func containerName(_ containerID: String) -> String { "web" }
            var haptics: [HapticEvent] = []
            init(monitoring: DockerMonitoring) { monitoringService = monitoring }
            func triggerHaptic(_ event: HapticEvent) { haptics.append(event) }
            func mayApplyResult(for serverID: UUID) -> Bool { hostConfig.id == serverID }
            func appendActionTranscript(_ entry: ActionTranscriptEntry) { transcript.append(entry) }
            var refreshes = 0
            var notedDuringRefresh = false
            @discardableResult func refreshDockerNow() async -> Int {
                if runningActions.action(on: hostConfig.id) != nil { notedDuringRefresh = true }
                refreshes += 1
                return refreshes
            }
            func applySimulatedContainerAction(_ action: DockerCommandAction, containerID: String) {}
            /// Set to select another server while the sudo password is looked up.
            var switchesServerDuringLookup = false
            func containerAccess(for containerID: String?, on host: HostConfig) async -> ContainerAccess {
                if switchesServerDuringLookup { hostConfig = HostConfig() }
                return .sudo(password: "pw")
            }
        }

        """#

    static let dockerScenarios = #"""
        func docker(
            _ label: String, outcome: Result<String, Error> = .success(""), otherServer: Bool = false,
            switchesDuringLookup: Bool = false, busy: Bool = false
        ) async -> String {
            let monitoring = DockerMonitoring(outcome: outcome)
            let vm = await AppViewModel(monitoring: monitoring)
            let before = await vm.hostConfig.id
            let reboot = RunningAction(serverID: before, action: "reboot", target: "", title: "Reboot")
            await MainActor.run {
                vm.switchesServerDuringLookup = switchesDuringLookup
                if busy { _ = vm.runningActions.begin(reboot) }
            }
            let expected = otherServer ? UUID() : await vm.hostConfig.id
            let result = await vm.performDockerAction(.remove, containerID: "web1", expectedServerID: expected)
            let shown: String
            switch result {
            case .success(let message): shown = "success:\(message)"
            case .failure(let message): shown = "failure:\(message)"
            case .unknown: shown = "unknown"
            case .sudoRefused(let failure, _): shown = "sudo:\(failure)"
            }
            let sent = await monitoring.sent.count
            let transcript = await vm.transcript.last.map { "\($0.outcome)" } ?? "none"
            let haptic = await vm.haptics.last.map { "\($0)" } ?? "none"
            let owner = await vm.runningActions.action(on: before).map { $0.id == reboot.id ? "reboot" : "other" } ?? "none"
            // After a failure the list is read in a task of its own.
            try? await Task.sleep(nanoseconds: 200_000_000)
            print("\(label) owner=\(owner) during-refresh=\(await vm.notedDuringRefresh)")
            let refreshes = await vm.refreshes
            return "\(label) sent=\(sent) shown=\(shown) transcript=\(transcript) haptic=\(haptic) refreshes=\(refreshes)"
        }

        async let ok = docker("docker-ok")
        async let failed = docker("docker-failed", outcome: .failure(ServerSaid()))
        async let other = docker("docker-other-server", otherServer: true)
        async let switched = docker("docker-switched-during-lookup", switchesDuringLookup: true)
        for line in await [ok, failed, other, switched] { print(line) }
        let lostAnswer = RemoteCommandOutcomeUnknown(lostBecause: "SSH command timed out", connectionDropped: false)
        async let lost = docker("docker-lost", outcome: .failure(lostAnswer))
        async let refused = docker("docker-sudo-refused", outcome: .failure(SudoRefusal(failure: .wrongPassword)))
        for line in await [lost, refused] { print(line) }
        print(await docker("docker-busy", busy: true))
        """#

    /// Issue #26 item 25: preserve the screen result, haptic and transcript for Docker actions. The list is read
    /// again after every action that was sent, also when it failed or its answer was lost.
    @Test(.timeLimit(.minutes(5)))
    func dockerActionsReportSuccessAndFailure() throws {
        let connection = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ConnectionState: Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let result = try Self.quickActionResult()
        let handler = try ConnectionLifecycleRuntimeTests.declaration(
            "func performDockerAction(", in: "Nodex/App/AppViewModel+Docker.swift")
        let extra = connection + "\n\n" + result + "\n\n" + Self.dockerViewModel
            + "extension AppViewModel {\n" + handler + "\n}\n"
        Self.expect(try Self.run(extra: extra, scenarios: Self.dockerScenarios), [
            "docker-ok sent=1 shown=success:Done transcript=success haptic=success refreshes=1",
            "docker-failed sent=1 shown=failure:Error response from daemon: No such container transcript=failure haptic=error refreshes=1",
            "docker-other-server sent=0 shown=failure:The active server changed. Nothing was sent. transcript=none haptic=warning refreshes=0",
            "docker-switched-during-lookup sent=0 shown=failure:The active server changed. Nothing was sent. transcript=none haptic=warning refreshes=0",
            "docker-lost sent=1 shown=unknown transcript=unknown haptic=warning refreshes=1",
            "docker-sudo-refused sent=1 shown=sudo:wrongPassword transcript=failure haptic=error refreshes=0",
            // The action is over once its outcome is known, not after the list was read again. A refused one leaves
            // the server to the action that runs there.
            "docker-ok owner=none during-refresh=false",
            "docker-failed owner=none during-refresh=false",
            "docker-other-server owner=none during-refresh=false",
            "docker-switched-during-lookup owner=none during-refresh=false",
            "docker-lost owner=none during-refresh=false",
            "docker-sudo-refused owner=none during-refresh=false",
            "docker-busy owner=reboot during-refresh=false",
            "docker-busy sent=0 shown=failure:Nothing was sent: Reboot is still running on this server. Try again when it has ended. transcript=none haptic=warning refreshes=0",
        ])
    }

    /// The clock of the transcript test: each reading is one second later than the one before.
    static let steppingClock = #"""
        @MainActor enum Clock {
            static var reads = 0
            static func now() -> Date { reads += 1; return Date(timeIntervalSince1970: TimeInterval(reads)) }
        }
        @MainActor func transcript(_ label: String, _ entry: ActionTranscriptEntry?, server: UUID) {
            guard let entry else { return print(label, "none") }
            print(
                label, entry.serverID == server ? "own" : "foreign", entry.feature, entry.target, entry.command,
                entry.privilege, entry.summary, entry.evidence, entry.outcome,
                "\(entry.timestamp.timeIntervalSince1970)+\(entry.duration)", separator: "|")
        }

        """#

    static let serverTranscriptScenarios = #"""
        @MainActor func act(
            _ label: String, demo: Bool = false, reply: Reply = .exit(0, ""),
            _ run: (AppViewModel, UUID) async -> QuickActionResult
        ) async {
            let shell = FakeShell { line in
                if line.contains("systemctl") || line.contains("shutdown") { return reply }
                return .exit(0, "")
            }
            let vm = AppViewModel(sshClient: SSHClient(shell: shell))
            vm.isDemoMode = demo
            let server = vm.hostConfig.id
            Clock.reads = 0
            _ = await run(vm, server)
            transcript(label, vm.transcript.last, server: server)
        }
        func restart(_ vm: AppViewModel, _ id: UUID) async -> QuickActionResult {
            await vm.manageService("nginx.service", action: .restart, expectedServerID: id, sudoPassword: "pw")
        }
        func status(_ vm: AppViewModel, _ id: UUID) async -> QuickActionResult {
            await vm.manageService("nginx.service", action: .status, expectedServerID: id, sudoPassword: nil)
        }
        func reboot(_ vm: AppViewModel, _ id: UUID) async -> QuickActionResult {
            await vm.serverPowerAction(.reboot, expectedServerID: id, sudoPassword: "pw")
        }
        func elsewhere(_ vm: AppViewModel, _ id: UUID) async -> QuickActionResult {
            await vm.serverPowerAction(.reboot, expectedServerID: UUID(), sudoPassword: "pw")
        }
        await act("service-demo", demo: true, restart)
        await act("service-demo-status", demo: true, status)
        await act("service-done", restart)
        await act("service-status", reply: .exit(0, "active"), status)
        await act("service-failed", reply: .exit(1, "Unit is masked. password=hunter2"), restart)
        await act("service-lost", reply: .drop, restart)
        await act("power-demo", demo: true, reboot)
        await act("power-returned", reboot)
        await act("power-dropped", reply: .drop, reboot)
        await act("power-failed", reply: .exit(1, "Access denied"), reboot)
        await act("power-refused", elsewhere)
        """#

    static let dockerTranscriptScenarios = #"""
        @MainActor func act(
            _ label: String, demo: Bool = false, outcome: Result<String, Error> = .success(""), switches: Bool = false
        ) async {
            let vm = AppViewModel(monitoring: DockerMonitoring(outcome: outcome))
            vm.isDemoMode = demo
            vm.switchesServerDuringLookup = switches
            let server = vm.hostConfig.id
            Clock.reads = 0
            _ = await vm.performDockerAction(.restart, containerID: "web1", expectedServerID: server)
            transcript(label, vm.transcript.last, server: server)
        }
        await act("docker-demo", demo: true)
        await act("docker-silent")
        await act("docker-answer", outcome: .success("web1\n"))
        await act("docker-failed", outcome: .failure(ServerSaid()))
        await act("docker-lost", outcome: .failure(
            RemoteCommandOutcomeUnknown(lostBecause: "SSH command timed out", connectionDropped: false)))
        await act("docker-switched", switches: true)
        """#

    /// Every field that the ten outcomes record, with a clock that steps at each reading: a simulated service or
    /// power action is stamped at its end, a simulated container action at its start, and a real container action
    /// only after its access is known.
    @Test(.timeLimit(.minutes(5)))
    func everyOutcomeRecordsItsOwnFields() throws {
        func handler(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
                .replacingOccurrences(of: "Date()", with: "Clock.now()")
        }
        let services = "Nodex/App/AppViewModel+ServiceActions.swift"
        let models = try ["enum ServiceAction: String, ", "enum ServerPowerAction: String, "].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift")
        }
        let server = try Self.steppingClock + Self.quickActionResult() + Self.viewModel
            + models.joined(separator: "\n\n") + "\n\nextension AppViewModel {\n"
            + handler("func manageService(", in: services) + "\n\n" + handler("func serverPowerAction(", in: services)
            + "\n}\n"
        let restart = "own|service.restart|nginx.service|systemctl restart 'nginx.service'"
        let status = "own|service.status|nginx.service|systemctl is-active 'nginx.service' || true"
        let reboot = "own|server.reboot|test-host|shutdown -r now"
        func lost(_ reason: String) -> String {
            "Outcome unknown: the command may have run, but its result was lost (\(reason)). Nodex did not send it"
                + " again; check the server before you retry."
        }
        let closed = lost("SSH connection failed: Shell session closed")
        let masked = "SSH command failed: Exit 1: Unit is masked. password=[REDACTED]"
        let denied = "SSH command failed: Exit 1: Access denied"
        Self.expect(try Self.run(extra: server, scenarios: Self.serverTranscriptScenarios), [
            "service-demo|\(restart)|sudo|Simulated success|demo mode|success|1.0+0.5",
            "service-demo-status|\(status)|user|Simulated success|demo mode|success|1.0+0.5",
            "service-done|\(restart)|sudo|Done||success|1.0+1.0",
            "service-status|\(status)|user|active|active|success|1.0+1.0",
            "service-failed|\(restart)|sudo|\(masked)|\(masked)|failure|1.0+1.0",
            "service-lost|\(restart)|sudo|\(closed)|\(closed)|unknown|1.0+1.0",
            "power-demo|\(reboot)|sudo|Simulated Reboot|demo mode|success|1.0+0.5",
            "power-returned|\(reboot)|sudo|Reboot initiated|remote command accepted|success|1.0+1.0",
            "power-dropped|\(reboot)|sudo|Reboot initiated (disconnect expected)|\(closed)|success|1.0+1.0",
            "power-failed|\(reboot)|sudo|\(denied)|\(denied)|failure|1.0+1.0",
            "power-refused none",
        ])

        let connection = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ConnectionState: Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        // The access lookup reads the clock once, so an action stamped before it would start at 1.
        let docker = try Self.steppingClock + connection + "\n\n" + Self.quickActionResult() + "\n\n"
            + Self.dockerViewModel.replacingOccurrences(
                of: "if switchesServerDuringLookup", with: "_ = Clock.now(); if switchesServerDuringLookup")
            + "extension AppViewModel {\n"
            + handler("func performDockerAction(", in: "Nodex/App/AppViewModel+Docker.swift") + "\n}\n"
        let web = "own|docker.restart|web1|docker restart web1"
        let refusal = "Error response from daemon: No such container"
        let timedOut = lost("SSH command timed out")
        Self.expect(try Self.run(extra: docker, scenarios: Self.dockerTranscriptScenarios), [
            "docker-demo|\(web)|user|Simulated restart|demo mode|success|1.0+1.0",
            "docker-silent|\(web)|sudo|Done|remote command accepted|success|2.0+1.0",
            "docker-answer|\(web)|sudo|web1|web1|success|2.0+1.0",
            "docker-failed|\(web)|sudo|\(refusal)|\(refusal)|failure|2.0+1.0",
            "docker-lost|\(web)|sudo|\(timedOut)|\(timedOut)|unknown|2.0+1.0",
            "docker-switched none",
        ])
    }

    static let resendScenarios = #"""
        /// SudoSessionCache.prime's ticket probe, `sudo -n true`, which its caller marks read-only: its reply never
        /// comes (it times out after 5 s), or its status line comes back unreadable.
        func probe(_ label: String, reply: Reply) async {
            let shell = FakeShell { $0.contains("sudo -n true") ? reply : .exit(0, "") }
            let client = SSHClient(shell: shell)
            let outcome: String
            do {
                try await client.primeSudoTicket(on: HostConfig(), password: "pw", passwordIsTyped: true, channel: .ops)
                outcome = "ok"
            } catch {
                outcome = describe(error)
            }
            let direct = await client.directSends.filter { $0.contains("sudo") }.count
            print("\(label) shell=\(await shell.sent("sudo -n true")) direct=\(direct) result=\(outcome)")
        }

        /// A read-only status probe whose status line comes back unreadable; its one direct attempt times out.
        func unreadableThenDirectTimeout() async {
            let command = "cat /proc/loadavg"
            let shell = FakeShell { $0.contains(command) ? .exit(-1, "") : .exit(0, "") }
            let client = SSHClient(shell: shell)
            await client.failNextDirect(with: SSHError.timeout)
            let outcome: String
            do {
                let result = try await client.executeWithStatus(on: HostConfig(), rawCommand: command, readOnly: true)
                outcome = "ok:\(result.exitCode)"
            } catch {
                outcome = describe(error)
            }
            let direct = await client.directSends.count
            print("ro-unreadable-direct-timeout shell=\(await shell.sent(command)) direct=\(direct) result=\(outcome)")
        }

        async let timedOut: Void = probe("sudo-probe-timeout", reply: .silent)
        async let unreadable: Void = probe("sudo-probe-unreadable", reply: .exit(-1, ""))
        async let statusTimeout: Void = unreadableThenDirectTimeout()
        _ = await (timedOut, unreadable, statusTimeout)
        """#

    /// D48 blocker 2: a command that runs sudo is never sent again on the direct channel, even when its caller
    /// marks it read-only (SudoSessionCache.prime's ticket probe); and a status probe whose one direct attempt fails
    /// gets no second direct attempt.
    @Test(.timeLimit(.minutes(5)))
    func sudoProbeAndStatusFallbackSendOnce() throws {
        Self.expect(try Self.run(scenarios: Self.resendScenarios), [
            "sudo-probe-timeout shell=1 direct=0 result=other:SSH command timed out.",
            "sudo-probe-unreadable shell=1 direct=0 result=ok",
            "ro-unreadable-direct-timeout shell=1 direct=1 result=other:SSH command timed out.",
        ])
    }

    static let sudoPrimeScenarios = #"""
        let secret = "hunter2 'x' \\ secret"

        /// SudoSessionCache.prime against a fake shell: the ticket probe and the sudo -v line are answered per
        /// scenario. `fed` counts the priming command lines sent; `leak` says whether the password is in the
        /// text the user would see, in any line the shell received other than its own password line, or in the
        /// command line; `fast` is under 2 s end to end.
        func prime(
            _ label: String, probe: Reply = .exit(1, "sudo: a password is required"), reply: Reply,
            timeout: TimeInterval = 10, password: String = secret
        ) async {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return reply }
                if line.contains("sudo -n true") { return probe }
                return .exit(0, "")
            }
            let client = SSHClient(shell: shell)
            let started = Date()
            let outcome: String
            var shown = ""
            do {
                let host = HostConfig()
                try await client.sudoSessions.prime(
                    SudoSession(server: host, client: client), password: password, for: SSHServerID(host),
                    channel: .ops, timeout: timeout)
                outcome = "ok"
            } catch {
                outcome = describe(error)
                shown = error.localizedDescription
            }
            let fast = Date().timeIntervalSince(started) < 2
            let lines = await shell.received
            let onWire = lines.filter { $0.contains(password) && $0 != password + "\n" }.count
            let leak = shown.contains(password) || onWire > 0
            print("\(label) fed=\(await shell.sent("{ head -n 1 || :; } | LC_ALL=C sudo -S -p '' -v")) leak=\(leak) fast=\(fast) result=\(outcome)")
        }

        /// A session in which sudo has accepted `password`, if there is one, on a shell of its own.
        func session(having password: String?, for host: HostConfig) async -> SudoSessionCache {
            let sessions = SudoSessionCache()
            guard let password else { return sessions }
            let shell = FakeShell { line in
                line.contains("sudo -n true") ? .exit(1, "sudo: a password is required") : .exit(0, "")
            }
            let client = SSHClient(shell: shell, sudoSessions: sessions)
            try? await client.primeSudoTicket(on: host, password: password, passwordIsTyped: true, channel: .ops)
            return sessions
        }

        /// The sudo ticket cache around SSHClient.primeSudoTicket: a password sudo rejects as wrong leaves the
        /// session cache; a different password that fails leaves the cached one alone; a correct one never clears.
        func cacheAfterPrime(_ label: String, cached: String, typed: String, reply: Reply) async {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return reply }
                if line.contains("sudo -n true") { return .exit(1, "sudo: a password is required") }
                return .exit(0, "")
            }
            let host = HostConfig()
            let client = SSHClient(shell: shell, sudoSessions: await session(having: cached, for: host))
            let outcome: String
            do {
                try await client.primeSudoTicket(on: host, password: typed, passwordIsTyped: true, channel: .ops)
                outcome = "ok"
            } catch {
                outcome = describe(error)
            }
            let after = await client.getCachedSudoPassword(for: host) ?? "none"
            print("\(label) result=\(outcome) cache=\(after)")
        }

        /// The way an action takes: the password goes with the command's plan. Only one that sudo took is kept, and
        /// a rejected one is remembered, so that a saved password is not sent again and again.
        func cacheAfterPlan(_ label: String, cached: String?, used: String, probe: Int, reply: Reply) async {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return reply }
                if line.contains("sudo -n true") { return .exit(probe, probe == 0 ? "" : "sudo: a password is required") }
                return .exit(0, "")
            }
            let host = HostConfig()
            let client = SSHClient(shell: shell, sudoSessions: await session(having: cached, for: host))
            let plan = RemoteCommandPlan.shell("systemctl restart nginx", timeout: 5, privilege: .sudo)
            let outcome: String
            do {
                _ = try await client.execute(on: host, plan: plan, sudoPassword: used)
                outcome = "ok"
            } catch {
                outcome = describe(error)
            }
            let after = await client.getCachedSudoPassword(for: host) ?? "none"
            let rejected = await client.sudoRejected(used, for: host)
            print("\(label) result=\(outcome) cache=\(after) rejected=\(rejected) sent=\(await shell.sent("systemctl restart"))")
        }

        async let wrong: Void = prime("wrong", reply: .exit(1, "Sorry, try again."))
        async let slowWrong: Void = prime("wrong-still-reading", reply: .partial("Sorry, try again."), timeout: 0.5)
        async let silent: Void = prime("silent", reply: .silent, timeout: 0.5)
        async let correct: Void = prime("correct", reply: .exit(0, ""))
        async let empty: Void = prime("empty", reply: .exit(1, "sudo: no password was provided"), password: "")
        async let sudoers: Void = prime("not-in-sudoers", reply: .exit(1, "bob is not in the sudoers file.  This incident will be reported."))
        async let missing: Void = prime("missing", probe: .exit(127, "sh: sudo: command not found"), reply: .silent)
        async let other: Void = prime("other", reply: .exit(1, "sudo: unable to resolve host x"))
        // The probe is denied by a command allowlist, yet sudo -v takes the password: the password step still runs.
        async let allowlist: Void = prime("probe-denied-then-ok", probe: .exit(1, "Sorry, user bob is not allowed to execute '/usr/bin/true' as root on h."), reply: .exit(0, ""))
        async let deniedWrong: Void = prime("probe-denied-then-wrong", probe: .exit(1, "bob is not in the sudoers file."), reply: .exit(1, "Sorry, try again."))
        // The terminal echoed the typed-ahead password into the output of an unclassified failure and a rejection.
        async let echoedOther: Void = prime("echoed-other", reply: .exit(1, "sudo: account expired\n\(secret)\nsudo: abort"))
        async let echoedWrong: Void = prime("echoed-wrong", reply: .exit(1, "\(secret)\nSorry, try again."))
        _ = await (wrong, slowWrong, silent, correct, empty, sudoers, missing, other, allowlist, deniedWrong, echoedOther, echoedWrong)

        async let evictsWrong: Void = cacheAfterPrime("cache-wrong", cached: "old", typed: "old", reply: .exit(1, "Sorry, try again."))
        async let keepsOther: Void = cacheAfterPrime("cache-other-typed", cached: "good", typed: "bad", reply: .exit(1, "Sorry, try again."))
        async let keepsSudoers: Void = cacheAfterPrime("cache-sudoers", cached: "old", typed: "old", reply: .exit(1, "bob is not in the sudoers file."))
        async let keepsOk: Void = cacheAfterPrime("cache-correct", cached: "good", typed: "good", reply: .exit(0, ""))
        // A password that is a substring of sudo's own words ("," is in "Sorry, try again."): the classifier sees
        // the unstripped text, so it is still a wrong password and leaves the cache, and the message shows no password.
        async let oneLetter: Void = prime("one-letter-wrong", reply: .exit(1, "Sorry, try again."), password: ",")
        async let oneLetterCache: Void = cacheAfterPrime("cache-one-letter", cached: ",", typed: ",", reply: .exit(1, "Sorry, try again."))
        // Same bytes, different Unicode spelling: not the cached password, so the cache stays.
        async let composed: Void = cacheAfterPrime("cache-unicode", cached: "caf\u{e9}", typed: "cafe\u{301}", reply: .exit(1, "Sorry, try again."))
        _ = await (evictsWrong, keepsOther, keepsSudoers, keepsOk, oneLetter, oneLetterCache, composed)

        async let planWrong: Void = cacheAfterPlan("plan-wrong", cached: "old", used: "old", probe: 1, reply: .exit(1, "Sorry, try again."))
        async let planRight: Void = cacheAfterPlan("plan-right", cached: nil, used: "good", probe: 1, reply: .exit(0, ""))
        async let planUnverified: Void = cacheAfterPlan("plan-unverified", cached: nil, used: "typo", probe: 0, reply: .silent)
        _ = await (planWrong, planRight, planUnverified)

        /// An empty password is still one input line (the newline), so the line-reading command returns.
        func emptyPassword() async {
            let shell = FakeShell { line in
                // sudo answers only after the input line, so the reply leaves the runner time to write it.
                if line.contains("sudo -S -p") { return .exitLater(1, "sudo: no password was provided") }
                if line.contains("sudo -n true") { return .exit(1, "sudo: a password is required") }
                return .exit(0, "")
            }
            let client = SSHClient(shell: shell)
            let outcome: String
            do {
                try await client.primeSudoTicket(on: HostConfig(), password: "", passwordIsTyped: true, channel: .ops)
                outcome = "ok"
            } catch {
                outcome = describe(error)
            }
            let blanks = await shell.received.filter { $0 == "\n" }.count
            print("empty-line blanks=\(blanks) result=\(outcome)")
        }
        await emptyPassword()

        /// Settings cleared or replaced the saved password: the session copy goes too.
        let clearedHost = HostConfig()
        let cleared = SSHClient(
            shell: FakeShell { _ in .exit(0, "") }, sudoSessions: await session(having: "old", for: clearedHost))
        let before = await cleared.getCachedSudoPassword(for: clearedHost) ?? "none"
        await cleared.clearCachedSudoPassword(for: clearedHost)
        let after = await cleared.getCachedSudoPassword(for: clearedHost) ?? "none"
        print("cache-cleared before=\(before) after=\(after)")
        """#

    /// Issue #26 item 4 (D52, D54) and its review round 2. A wrong sudo password is reported as such, fast; not
    /// being in sudoers and a missing sudo stay distinct; a timeout stays a timeout (the runner no longer reads
    /// sudo's words from a timed-out command); a correct password primes as before. The command is the one-line
    /// head feed and the password is never in it or in any text shown. A denied probe goes on to the password
    /// step unless sudo is missing. A rejected password leaves the session cache.
    @Test(.timeLimit(.minutes(5)))
    func sudoPrimeReportsAWrongPasswordFast() throws {
        Self.expect(try Self.run(extra: "", scenarios: Self.sudoPrimeScenarios), [
            "wrong fed=1 leak=false fast=true result=wrong-sudo-password",
            "wrong-still-reading fed=1 leak=false fast=true result=other:SSH command timed out.",
            "silent fed=1 leak=false fast=true result=other:SSH command timed out.",
            "correct fed=1 leak=false fast=true result=ok",
            "empty fed=1 leak=false fast=true result=wrong-sudo-password",
            "not-in-sudoers fed=1 leak=false fast=true result=not-in-sudoers",
            "missing fed=0 leak=false fast=true result=sudo-unavailable",
            "other fed=1 leak=false fast=true result=sudo-rejected",
            "probe-denied-then-ok fed=1 leak=false fast=true result=ok",
            "probe-denied-then-wrong fed=1 leak=false fast=true result=wrong-sudo-password",
            "echoed-other fed=1 leak=false fast=true result=sudo-rejected",
            "echoed-wrong fed=1 leak=false fast=true result=wrong-sudo-password",
            "cache-wrong result=wrong-sudo-password cache=none",
            "cache-other-typed result=wrong-sudo-password cache=good",
            "cache-sudoers result=not-in-sudoers cache=old",
            "cache-correct result=ok cache=good",
            "cache-cleared before=old after=none",
            "one-letter-wrong fed=1 leak=false fast=true result=wrong-sudo-password",
            "cache-one-letter result=wrong-sudo-password cache=none",
            "cache-unicode result=wrong-sudo-password cache=caf\u{e9}",
            "plan-wrong result=wrong-sudo-password cache=none rejected=true sent=0",
            "plan-right result=ok cache=good rejected=false sent=1",
            "plan-unverified result=ok cache=none rejected=false sent=1",
            "empty-line blanks=1 result=wrong-sudo-password",
        ])
    }

    static let rejectionScenarios = #"""
        /// One server account with a password. A terminal is unlocked once sudo has taken it there.
        final class Account: @unchecked Sendable {
            private let lock = NSLock()
            private var unlocked = false
            private(set) var steps = 0
            func reply(to line: String, accepts: Bool, slowProbe: Bool = false, slowStep: Bool = false) -> Reply {
                lock.lock()
                defer { lock.unlock() }
                if line.contains("sudo -S -p") {
                    steps += 1
                    if accepts { unlocked = true }
                    let code = unlocked ? 0 : 1
                    return slowStep ? .exitLater(code, "Sorry, try again.") : .exit(code, "Sorry, try again.")
                }
                if line.contains("sudo -n true") {
                    let code = unlocked ? 0 : 1
                    return slowProbe ? .exitLater(code, "") : .exit(code, "")
                }
                return .exit(0, "")
            }
        }
        let read = "journalctl -n 5"

        func attempt(
            _ client: SSHClient, _ host: HostConfig, _ password: String, typed: Bool = false, on channel: RemoteCommandChannel = .ops
        ) async -> String {
            let plan = RemoteCommandPlan.shell(read, timeout: 5, channel: channel, privilege: .sudo)
            do {
                _ = try await client.execute(on: host, plan: plan, sudoPassword: password, passwordIsTyped: typed)
                return "ok"
            } catch {
                return describe(error)
            }
        }

        /// A service page reads its details and its timeline at once, on two shells, while the alerts are read.
        func together() async {
            let account = Account()
            let shell = FakeShell { account.reply(to: $0, accepts: false, slowStep: true) }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            async let details = attempt(client, host, "saved")
            async let timeline = attempt(client, host, "saved", on: .logs)
            async let alerts = attempt(client, host, "saved")
            let results = await [details, timeline, alerts]
            print("together results=\(Set(results).sorted()) steps=\(account.steps) reads=\(await shell.sent(read))")
        }

        /// The saved password is rejected, the user mistypes, and the next read brings the saved one again.
        func afterATypo() async {
            let account = Account()
            let client = SSHClient(shell: FakeShell { account.reply(to: $0, accepts: false) })
            let host = HostConfig()
            _ = await attempt(client, host, "saved")
            _ = await attempt(client, host, "typo", typed: true)
            let again = await attempt(client, host, "saved")
            print("typo again=\(again) steps=\(account.steps)")
            // A disconnect, as before every reconnect.
            await client.sudoSessions.connectionEnded(for: SSHServerID(host))
            let reconnected = await attempt(client, host, "saved")
            print("reconnected=\(reconnected) steps=\(account.steps)")
            let typed = await attempt(client, host, "saved", typed: true)
            print("typed-again=\(typed) steps=\(account.steps)")
            await client.clearCachedSudoPassword(for: host)
            _ = await attempt(client, host, "saved")
            print("after-settings steps=\(account.steps)")
        }

        /// Two callers find the shell locked. The first unlocks it, and sudo would then take what the second one brings
        /// unread.
        func uncheckedPassword() async {
            let account = Account()
            let shell = FakeShell { account.reply(to: $0, accepts: true, slowProbe: true) }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            async let good = attempt(client, host, "good")
            await waitUntilSent(shell, "sudo -n true")
            async let typo = attempt(client, host, "typo", typed: true)
            let results = await [good, typo]
            let kept = await client.getCachedSudoPassword(for: host) ?? "none"
            print("unchecked results=\(results) steps=\(account.steps) kept=\(kept)")
        }

        /// The connection ends while the second caller waits for its turn: it must not dial again.
        func disconnectedWhileWaiting() async {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return .exitLater(0, "") }
                return line.contains("sudo -n true") ? .exit(1, "") : .exit(0, "")
            }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            async let first = attempt(client, host, "good")
            await waitUntilSent(shell, "sudo -S -p")
            async let second = attempt(client, host, "good", on: .logs)
            try? await Task.sleep(nanoseconds: 80_000_000)
            await client.sudoSessions.connectionEnded(for: SSHServerID(host))
            _ = await first
            print("waiting=\(await second) steps=\(await shell.sent("sudo -S -p"))")
        }
        _ = await (together(), afterATypo(), uncheckedPassword(), disconnectedWhileWaiting())
        """#

    /// Servers lock an account after about three failed attempts. A password that Nodex sends by itself costs one,
    /// however many reads start together, and none after a typing error or a reconnect.
    @Test(.timeLimit(.minutes(5)))
    func aRejectedPasswordIsNotSentAgainByItself() throws {
        Self.expect(try Self.run(scenarios: Self.rejectionScenarios), [
            "together results=[\"wrong-sudo-password\"] steps=1 reads=0",
            "typo again=wrong-sudo-password steps=2",
            "reconnected=wrong-sudo-password steps=2",
            "typed-again=wrong-sudo-password steps=3",
            "after-settings steps=4",
            "unchecked results=[\"ok\", \"ok\"] steps=1 kept=good",
            "waiting=not-sent steps=1",
        ])
    }

    static let ticketScenarios = #"""
        /// Where the lines that matter came, in their order.
        func order(_ shell: FakeShell) async -> String {
            await shell.received.compactMap { line in
                if line.contains("sudo -k </dev/null") { return "drop" }
                if line.contains("sudo -S -p") { return "password" }
                return line.contains("systemctl restart") ? "restart" : nil
            }.joined(separator: ",")
        }

        /// The saved password is cleared while an action runs, or while its password is being checked.
        func clearedDuring(_ label: String, _ moment: String) async {
            let shell = FakeShell { line in
                if line.contains("sudo -n true") { return .exit(1, "sudo: a password is required") }
                return line.contains(moment) ? .exitLater(0, "") : .exit(0, "")
            }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            let plan = RemoteCommandPlan.shell("systemctl restart nginx", timeout: 5, privilege: .sudo)
            let action = Task { try await client.execute(on: host, plan: plan, sudoPassword: "old") }
            await waitUntilSent(shell, moment)
            await client.clearCachedSudoPassword(for: host)
            let result: String
            do { _ = try await action.value; result = "ok" } catch { result = describe(error) }
            await waitUntilSent(shell, "sudo -k")
            let kept = await client.getCachedSudoPassword(for: host) ?? "none"
            print("\(label) result=\(result) order=\(await order(shell)) kept=\(kept)")
        }

        /// A server whose shells are not open, and one whose shell was closed, get no line and no new connection.
        func withoutAShell() async {
            let shell = FakeShell { _ in .exit(0, "") }
            let client = SSHClient(shell: shell)
            let host = HostConfig()
            await client.clearCachedSudoPassword(for: host)
            _ = try? await client.execute(on: host, plan: .shell("uptime", timeout: 5))
            let before = await shell.received.count
            for runner in await (client.shellRunners[SSHServerID(host)] ?? [:]).values { await runner.close() }
            await client.clearCachedSudoPassword(for: host)
            try? await Task.sleep(nanoseconds: 200_000_000)
            print("closed-shell lines=\(await shell.received.count - before)")
        }
        _ = await (clearedDuring("during-action", "systemctl restart"), clearedDuring("during-check", "sudo -S -p"), withoutAShell())
        """#

    /// Clearing the saved password ends sudo's tickets on the open shells, or the next password typed would not be
    /// checked. An action that relies on a ticket keeps it to its end and reports its own result.
    @Test(.timeLimit(.minutes(5)))
    func aClearedPasswordTakesItsTicketsAlong() throws {
        Self.expect(try Self.run(scenarios: Self.ticketScenarios), [
            "during-action result=ok order=password,restart,drop kept=none",
            "during-check result=ok order=password,restart,drop kept=none",
            "closed-shell lines=0",
        ])
    }

    static let runningScenarios = #"""
        func text(_ result: QuickActionResult) -> String {
            switch result {
            case .success(let message): return "tick:\(message)"
            case .failure(let message), .unknown(let message), .sudoRefused(_, let message): return message
            }
        }

        let shell = FakeShell { line in
            if line.contains("restart") { return .exitLater(0, "") }
            return .exit(0, line.contains("is-active") ? "active" : "")
        }
        let vm = await AppViewModel(sshClient: SSHClient(shell: shell))
        let id = await vm.hostConfig.id
        func service(_ name: String, _ action: ServiceAction) async -> QuickActionResult {
            await vm.manageService(name, action: action, expectedServerID: id, sudoPassword: "pw")
        }
        let restart = Task { await service("postgresql.service", .restart) }
        await waitUntilSent(shell, "restart")
        print("noted=\(await vm.runningActions.action(on: id)?.statusTitle ?? "none")")
        print("second=\(text(await service("postgresql.service", .restart)))")
        print("power=\(text(await vm.serverPowerAction(.reboot, expectedServerID: id, sudoPassword: "pw")))")
        print("transcripts-of-refused=\(await vm.transcript.count)")
        print("status=\(text(await service("nginx.service", .status)))")
        print("first=\(text(await restart.value)) noted=\(await vm.runningActions.action(on: id) != nil)")
        print("next=\(text(await service("nginx.service", .stop))) restarts=\(await shell.sent("restart"))")
        print("reboots=\(await shell.sent(ServerPowerAction.reboot.command))")
        """#

    /// All actions of a server share one shell. While one runs, a further one is refused at once and never waits
    /// behind it, because it would then run minutes after the user confirmed it. A status check is no action.
    @Test(.timeLimit(.minutes(5)))
    func aSecondActionIsRefusedWhileOneRuns() throws {
        let services = "Nodex/App/AppViewModel+ServiceActions.swift"
        let models = try ["enum ServiceAction: String", "enum ServerPowerAction: String"].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift")
        }.joined(separator: "\n\n")
        let handlers = try ["func manageService(", "func serverPowerAction("].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: services)
        }.joined(separator: "\n\n")
        let extra = try Self.quickActionResult() + Self.viewModel + models
            + "\n\nextension AppViewModel {\n" + handlers + "\n}\n"
        let refusal = "Nothing was sent: Restart postgresql.service is still running on this server. Try again when it has ended."
        Self.expect(try Self.run(extra: extra, scenarios: Self.runningScenarios), [
            "noted=Restart postgresql.service is running",
            "second=\(refusal)",
            "power=\(refusal)",
            "transcripts-of-refused=0",
            "status=tick:active",
            "first=tick:Done noted=false",
            "next=tick:Done restarts=1",
            "reboots=0",
        ])
    }

    static let containerPasswordViewModel = #"""
        /// No sudo password is saved on this device.
        struct NoSecrets { func readString(id: String) -> String? { nil } }
        enum AppCredentialStore { static let live = NoSecrets() }

        /// The members the container password prompt uses.
        @MainActor
        final class AppViewModel {
            let sshClient: SSHClient
            var hostConfig = HostConfig()
            var connectionState: ConnectionState = .connected
            var dockerRefusedSudoPassword: Int?
            var dockerSudoNeedsNoPassword = false
            init(sshClient: SSHClient) { self.sshClient = sshClient }
            func refreshDockerNow() async {}
            func access() async -> String {
                switch await sudoAccess(on: hostConfig) {
                case nil: return "none"
                case .some(let access): return "sudo:" + (access.sudoPassword ?? "no-password")
                }
            }
        }

        """#

    static let containerPasswordScenarios = #"""
        /// The ticket is live, as after a service action: sudo asks for no password and says nothing about this one.
        /// `accepted` is the password that sudo took earlier on this connection.
        func typed(_ label: String, accepted: String?) async {
            final class Ticket: @unchecked Sendable { var isLive = false }
            let ticket = Ticket()
            if accepted == nil { ticket.isLive = true }
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { ticket.isLive = true }
                if line.contains("sudo -n true"), !ticket.isLive { return .exit(1, "sudo: a password is required") }
                return .exit(0, "")
            }
            let vm = await AppViewModel(sshClient: SSHClient(shell: shell))
            let host = await vm.hostConfig
            if let accepted {
                try? await vm.sshClient.primeSudoTicket(on: host, password: accepted, passwordIsTyped: true, channel: .ops)
            }
            let problem = await vm.useSudoPasswordForContainers("typo", expectedServerID: host.id) ?? "none"
            print("\(label) problem=\(problem) access=\(await vm.access())")
        }
        await typed("after-an-action", accepted: "good")
        await typed("passwordless-server", accepted: nil)
        """#

    /// The container prompt keeps only a password that sudo has checked. Where sudo asks for none, root's containers
    /// are still read, without a password.
    @Test(.timeLimit(.minutes(5)))
    func theContainerPromptKeepsNoUncheckedPassword() throws {
        let docker = "Nodex/App/AppViewModel+Docker.swift"
        let connection = try ConnectionLifecycleRuntimeTests.declaration(
            "enum ConnectionState: Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let members = try [
            "func useSudoPasswordForContainers(", "func sudoAccess(", "func containerErrorText(",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: docker) }.joined(separator: "\n\n")
        let extra = connection + "\n\n" + Self.containerPasswordViewModel + "extension AppViewModel {\n" + members + "\n}\n"
        Self.expect(try Self.run(extra: extra, scenarios: Self.containerPasswordScenarios), [
            "after-an-action problem=none access=sudo:good",
            "passwordless-server problem=none access=sudo:no-password",
        ])
    }

    static let endlessStatusScenarios = #"""
        let shell = FakeShell { $0.contains("uptime") ? .endless("0" + String(repeating: "x", count: 100)) : .exit(0, "alpha") }
        nonisolated(unsafe) var opened = 0
        let runner = PTYCommandRunner {
            opened += 1
            return PTYShellSession(shell: shell)
        }
        let started = Date()
        let result = try await runner.runWithStatus(command: "uptime", timeout: 20)
        print("status=\(result.exitCode) output=\(result.output.contains("xxx")) fast=\(Date().timeIntervalSince(started) < 10)")
        let next = try await runner.runWithStatus(command: "hostname", timeout: 20)
        print("shells=\(opened) next=\(next.exitCode) output=\(next.output)")
        await runner.close()
        """#

    /// The status behind the end marker is a short number. A server that sends a line without an end there gets no
    /// more memory for it, and its answer counts as unreadable instead of waiting for the timeout. The next command gets
    /// a new shell, because the rest of the line would land in its output.
    @Test(.timeLimit(.minutes(5)))
    func statusLineWithoutAnEndIsUnreadable() throws {
        Self.expect(try Self.run(scenarios: Self.endlessStatusScenarios), ["status=-1 output=false fast=true", "shells=2 next=0 output=alpha"])
    }
}
