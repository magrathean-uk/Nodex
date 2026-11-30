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
        /// connection (the shell's output ends) shortly after the line has arrived, as a host going down does.
        enum Reply: Sendable {
            case exit(Int, String)
            case silent
            case drop
            /// Output arrives, but the command never ends (sudo printing "Sorry, try again." and reading on).
            case partial(String)
        }

        /// The remote end of the PTY shell. Records every line the runner writes and answers each wrapped
        /// command with the runner's own begin and end markers.
        actor FakeShell {
            private(set) var received: [String] = []
            private var session: PTYShellSession?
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
                case .drop:
                    // The host goes down a moment after the line arrived, when its write has long completed.
                    Task {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        session.drop()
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
            func close() async { continuation.finish() }
        }

        /// SSHClient's collaborators outside the functions under test: one real PTYCommandRunner per channel over
        /// the fake shell, and a direct exec channel that answers and counts.
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            let shell: FakeShell
            private var runners: [CommandChannel: PTYCommandRunner] = [:]
            private(set) var directSends: [String] = []
            private var directFailures: [Error] = []
            init(shell: FakeShell) { self.shell = shell }
            /// The next direct attempt fails with `error` (it times out, say).
            func failNextDirect(with error: Error) { directFailures.append(error) }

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
                if !directFailures.isEmpty { throw directFailures.removeFirst() }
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
            /// Simulates an Open Server Shortcut landing while the action is between its two checks.
            var switchServerOnAuthorize = false
            init(sshClient: SSHClient) { self.sshClient = sshClient }
            func triggerHaptic(_ event: HapticEvent) {}
            func appendActionTranscript(_ entry: ActionTranscriptEntry) { transcript.append(entry) }
            func requireAuthorizedRemoteAction(_ action: RemoteAction) throws {
                if switchServerOnAuthorize { hostConfig = HostConfig() }
            }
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
            switchBeforeSend: Bool = false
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
            if switchBeforeSend { await MainActor.run { vm.switchServerOnAuthorize = true } }
            let task = Task { await vm.serverPowerAction(action, expectedServerID: expected, sudoPassword: "pw") }
            if resetWhenSent {
                await waitUntilSent(shell, action.command)
                await client.resetRunner(for: host, channel: .ops)
            }
            let result = await task.value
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
        async let writePending = power("poweroff-write-pending", .poweroff, probe: 0, command: .exit(0, ""), writeLost: true)
        async let localReset = power("poweroff-local-reset", .poweroff, probe: 0, command: .silent, resetWhenSent: true)
        async let otherServer = power("reboot-other-server", .reboot, probe: 0, command: .exit(0, ""), expectOther: true)
        async let switched = power("reboot-switched-before-send", .reboot, probe: 0, command: .exit(0, ""), switchBeforeSend: true)
        for line in await [dropped, poweroffDropped, rejected, timedOut, returned, writePending, localReset, otherServer, switched] { print(line) }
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
            "func serverPowerAction(", in: "Nodex/App/AppViewModel+Services.swift")
        let extra = Self.viewModel + models + "\n\nextension AppViewModel {\n" + handler + "\n}\n"
        Self.expect(try Self.run(extra: extra, scenarios: Self.powerScenarios), [
            "reboot-dropped sent=1 shown=tick:Reboot initiated (disconnected) transcript=success disconnected=true",
            "poweroff-dropped sent=1 shown=tick:Power Off initiated (disconnected) transcript=success disconnected=true",
            "reboot-sudo-rejected sent=0 shown=wrong-sudo-password transcript=failure disconnected=false",
            "shutdown-timeout sent=1 shown=outcome-unknown transcript=failure disconnected=false",
            "reboot-returned sent=1 shown=tick:Reboot initiated transcript=success disconnected=true",
            "poweroff-write-pending sent=0 shown=outcome-unknown transcript=failure disconnected=false",
            "poweroff-local-reset sent=1 shown=outcome-unknown transcript=failure disconnected=false",
            // D55: the confirmation named another server, or the active one changed after the first check.
            "reboot-other-server sent=0 shown=other:SSH command failed: The active server changed. Nothing was sent. transcript=none disconnected=false",
            "reboot-switched-before-send sent=0 shown=other:SSH command failed: The active server changed. Nothing was sent. transcript=none disconnected=false",
        ])
    }

    static let resendScenarios = #"""
        /// SudoSession.prime's ticket probe, `sudo -n true`, which its caller marks read-only: its reply never
        /// comes (it times out after 5 s), or its status line comes back unreadable.
        func probe(_ label: String, reply: Reply) async {
            let shell = FakeShell { $0.contains("sudo -n true") ? reply : .exit(0, "") }
            let client = SSHClient(shell: shell)
            let outcome: String
            do {
                try await SudoSession(server: HostConfig(), client: client).prime(password: "pw", channel: .ops)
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
    /// marks it read-only (SudoSession.prime's ticket probe); and a status probe whose one direct attempt fails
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
        /// SudoSession.prime against a fake shell: the ticket probe and the `sudo -S -v` line are answered per
        /// scenario. `fed` counts the priming command lines sent; `fast` is under 2 s end to end.
        func prime(
            _ label: String, probe: Reply = .exit(1, "sudo: a password is required"), reply: Reply,
            timeout: TimeInterval = 10, password: String = "pw"
        ) async {
            let shell = FakeShell { line in
                if line.contains("sudo -S -p") { return reply }
                if line.contains("sudo -n true") { return probe }
                return .exit(0, "")
            }
            let client = SSHClient(shell: shell)
            let started = Date()
            let outcome: String
            do {
                try await SudoSession(server: HostConfig(), client: client)
                    .prime(password: password, channel: .ops, timeout: timeout)
                outcome = "ok"
            } catch {
                outcome = describe(error)
            }
            let fast = Date().timeIntervalSince(started) < 2
            print("\(label) fed=\(await shell.sent("IFS= read -r")) fast=\(fast) result=\(outcome)")
        }

        async let wrong: Void = prime("wrong", reply: .exit(1, "Sorry, try again."))
        async let slowWrong: Void = prime("wrong-still-reading", reply: .partial("Sorry, try again."), timeout: 0.5)
        async let silent: Void = prime("silent", reply: .silent, timeout: 0.5)
        async let correct: Void = prime("correct", reply: .exit(0, ""))
        async let empty: Void = prime("empty", reply: .silent, password: "")
        async let sudoers: Void = prime("not-in-sudoers", reply: .exit(1, "bob is not in the sudoers file.  This incident will be reported."))
        async let probeSudoers: Void = prime("probe-not-in-sudoers", probe: .exit(1, "bob is not in the sudoers file."), reply: .silent)
        async let missing: Void = prime("missing", probe: .exit(127, "sh: sudo: command not found"), reply: .silent)
        async let other: Void = prime("other", reply: .exit(1, "sudo: unable to resolve host x"))
        _ = await (wrong, slowWrong, silent, correct, empty, sudoers, probeSudoers, missing, other)
        """#

    /// Issue #26 item 4 (D52, D54): a wrong sudo password is reported as such, fast; not being in sudoers and a
    /// missing sudo stay distinct; a timeout with no rejection on screen stays a timeout; a correct password
    /// primes as before. The one-line feed is what makes sudo stop after a single try.
    @Test(.timeLimit(.minutes(5)))
    func sudoPrimeReportsAWrongPasswordFast() throws {
        Self.expect(try Self.run(scenarios: Self.sudoPrimeScenarios), [
            "wrong fed=1 fast=true result=wrong-sudo-password",
            "wrong-still-reading fed=1 fast=true result=wrong-sudo-password",
            "silent fed=1 fast=true result=other:SSH command timed out.",
            "correct fed=1 fast=true result=ok",
            "empty fed=0 fast=true result=wrong-sudo-password",
            "not-in-sudoers fed=1 fast=true result=not-in-sudoers",
            "probe-not-in-sudoers fed=0 fast=true result=not-in-sudoers",
            "missing fed=0 fast=true result=sudo-unavailable",
            "other fed=1 fast=true result=sudo-rejected",
        ])
    }
}
