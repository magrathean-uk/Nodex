import Foundation
import Testing

/// #7: a command the shell runner lost (it timed out, its shell session closed, or its status line came back
/// unreadable) is sent again on a direct exec channel only when its plan is read-only. A mutating or sudo
/// command runs once and reports that its outcome is unknown; an ordinary failure is reported as it is, whatever
/// its output says. These compile SSHClient's own execute functions (cut by name from RealSSHExecutor.swift),
/// the app's SudoSession and SSHRuntimePolicy, and NodexCore's RemoteCommandPlan and SSHRuntimePolicyLogic
/// against a fake shell runner and direct channel that count every send, so a regression in the app code
/// turns these red.
struct CommandFallbackRuntimeTests {
    static let executor = "Nodex/Services/SSH/Client/RealSSHExecutor.swift"
    static let abstractions = "Nodex/Services/SSH/Client/SSHAbstractions.swift"

    /// Every declaration in `path` that starts with `start`, each through its matching closing brace.
    static func declarations(_ start: String, in path: String) throws -> [String] {
        let text = try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
        var found: [String] = []
        var searchFrom = text.startIndex
        while let range = text.range(of: start, range: searchFrom..<text.endIndex) {
            let chars = Array(text[range.lowerBound...])
            var depth = 0
            var index = 0
            var inString = false
            var inLineComment = false
            var end: Int?
            while index < chars.count, end == nil {
                let char = chars[index]
                let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
                if inLineComment {
                    if char == "\n" { inLineComment = false }
                } else if inString {
                    if char == "\\" { index += 1 } else if char == "\"" { inString = false }
                } else if char == "/" && next == "/" {
                    inLineComment = true
                } else if char == "\"" {
                    inString = true
                } else if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 { end = index }
                }
                index += 1
            }
            guard let end else { throw SourceHarnessError.compileFailed("unbalanced \(start) in \(path)") }
            found.append(String(chars[0...end]))
            searchFrom = range.upperBound
        }
        if found.isEmpty { throw SourceHarnessError.compileFailed("missing \(start) in \(path)") }
        return found
    }

    static func run(_ scenarios: String) throws -> [String] {
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: abstractions)
        let channel = try ConnectionLifecycleRuntimeTests.declaration(
            "extension SSHClient.CommandChannel {", in: abstractions)
        let members =
            try declarations("func execute(\n        on server: HostConfig,\n        rawCommand: String,", in: executor)
            + declarations("func execute(\n        on server: HostConfig,\n        plan: RemoteCommandPlan,", in: executor)
        let program = prelude + "\n" + error + "\n" + channel + "\n\nextension SSHClient {\n"
            + members.joined(separator: "\n\n") + "\n}\n" + harness + scenarios
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/Services/SSH/Client/SSHRuntimePolicy.swift"],
            program: program,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let prelude = #"""
        import Foundation
        import NodexCore

        struct HostConfig: Sendable {
            var id = UUID()
            var username = "admin"
        }
        struct SSHServerID: Hashable, Sendable {
            let id: UUID
            init(_ server: HostConfig) { id = server.id }
        }
        struct PTYCommandResult {
            let output: String
            let exitCode: Int
        }
        enum HostKeyHoldCheck { static func verify() throws {} }

        /// The shell runner SSHClient keeps per channel: it hands each command to the client's fake shell.
        struct FakeRunner {
            let client: SSHClient
            func run(command: String, timeout: TimeInterval) async throws -> String {
                try await client.shellRun(command)
            }
        }

        /// SSHClient's collaborators outside its execute functions: a shell runner that fails with the scripted
        /// error, a direct exec channel that answers, and the sudo ticket check. Every send is recorded.
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            private(set) var shellSends: [String] = []
            private(set) var directSends: [String] = []
            private var shellFailure: Error?
            func script(_ failure: Error?) {
                shellFailure = failure
                shellSends = []
                directSends = []
            }
            func shellRun(_ command: String) throws -> String {
                shellSends.append(command)
                if let shellFailure { throw shellFailure }
                return "shell-ok"
            }
            func runner(for server: HostConfig, channel: CommandChannel) async throws -> FakeRunner {
                FakeRunner(client: self)
            }
            func authFailureError(for server: HostConfig) -> SSHError? { nil }
            func resetRunner(for server: HostConfig, channel: CommandChannel) async {}
            func resolveConnection(for server: HostConfig) async throws -> Int { 0 }
            func runDirectCommand(_ command: String, using connection: Int, timeout: TimeInterval) async throws -> String {
                directSends.append(command)
                return "direct-ok"
            }
            func recordCommandMetric(label: String, started: Date, output: String?, error: Error?, fallbackUsed: Bool) {}
            func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String {
                directSends.append(rawCommand)
                return "direct-ok"
            }
            /// The sudo ticket check (`sudo -n true`) passes; it is not a send of the action.
            func executeWithStatus(
                on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
                channel: CommandChannel = .ops, input: String? = nil, readOnly: Bool = false
            ) async throws -> PTYCommandResult {
                PTYCommandResult(output: "", exitCode: 0)
            }
        }
        extension SSHClient.CommandChannel {
            var metricLabel: String { "\(self)" }
        }

        """#

    static let harness = #"""

        let client = SSHClient()
        let host = HostConfig()

        func describe(_ result: Result<String, Error>) -> String {
            switch result {
            case .success(let output):
                return "ok:\(output)"
            case .failure(let error):
                if error.localizedDescription.lowercased().contains("outcome unknown") { return "outcome-unknown" }
                switch error as? SSHError {
                case .commandFailed?: return "command-failed"
                case .timeout?: return "timeout"
                case .connectionFailed?: return "connection-failed"
                case .authenticationFailed?: return "auth-failed"
                default: return "other:\(error)"
                }
            }
        }

        func scenario(_ label: String, shellFails failure: Error, _ call: (SSHClient) async throws -> String) async {
            await client.script(failure)
            let result: Result<String, Error>
            do { result = .success(try await call(client)) } catch { result = .failure(error) }
            let shell = await client.shellSends.count
            let direct = await client.directSends.count
            print("\(label) shell=\(shell) direct=\(direct) result=\(describe(result))")
        }

        """#

    /// Written against the plan API that predates the read-only flag, so the same program runs on the
    /// unfixed code (where each of these was sent a second time on the direct channel).
    static let mutatingScenarios = #"""
        let restart = RemoteCommandPlan.shell("systemctl restart nginx", timeout: 30)
        await scenario("mut-timeout", shellFails: SSHError.timeout) { try await $0.execute(on: host, plan: restart) }
        await scenario("mut-session-closed", shellFails: SSHError.connectionFailed("Shell session closed")) {
            try await $0.execute(on: host, plan: restart)
        }
        await scenario("mut-lost-status", shellFails: SSHError.commandFailed("Exit -1: ")) {
            try await $0.execute(on: host, plan: restart)
        }
        await scenario(
            "mut-failed-printf-output",
            shellFails: SSHError.commandFailed("Exit 1: printf: __nodex_tmp: invalid number")
        ) { try await $0.execute(on: host, plan: restart) }
        await scenario("sudo-timeout", shellFails: SSHError.timeout) {
            try await $0.execute(on: host, plan: restart.requiringSudo(), sudoPassword: "pw")
        }
        print("sudo-sent=\(await client.shellSends.first ?? "none")")
        await scenario("raw-timeout", shellFails: SSHError.timeout) {
            try await $0.execute(on: host, rawCommand: "tmux send-keys -t main -l 'make deploy'", timeout: 10, channel: .ops)
        }
        """#

    static let readOnlyScenarios = #"""
        let load = RemoteCommandPlan.shell("cat /proc/loadavg", timeout: 10, readOnly: true)
        await scenario("ro-timeout", shellFails: SSHError.timeout) { try await $0.execute(on: host, plan: load) }
        await scenario("ro-session-closed", shellFails: SSHError.connectionFailed("Shell session closed")) {
            try await $0.execute(on: host, plan: load)
        }
        await scenario("ro-lost-status", shellFails: SSHError.commandFailed("Exit -1: ")) {
            try await $0.execute(on: host, plan: load)
        }
        await scenario(
            "ro-failed-printf-output",
            shellFails: SSHError.commandFailed("Exit 1: printf: __nodex_tmp: invalid number")
        ) { try await $0.execute(on: host, plan: load) }
        await scenario("ro-auth", shellFails: SSHError.authenticationFailed("rejected")) {
            try await $0.execute(on: host, plan: load)
        }
        """#

    static func expect(_ lines: [String], _ expected: [String]) {
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// A service, container, process, power or tmux action the shell lost is not sent again: it runs once
    /// and the user sees that its outcome is unknown. A sudo action the same. A failure the command reported
    /// itself stays that failure, even when its output contains the runner's marker words.
    @Test(.timeLimit(.minutes(5)))
    func mutatingAndSudoCommandsRunOnceAndReportOutcomeUnknown() throws {
        let lines = try Self.run(Self.mutatingScenarios)
        Self.expect(lines, [
            "mut-timeout shell=1 direct=0 result=outcome-unknown",
            "mut-session-closed shell=1 direct=0 result=outcome-unknown",
            "mut-lost-status shell=1 direct=0 result=outcome-unknown",
            "mut-failed-printf-output shell=1 direct=0 result=command-failed",
            "sudo-timeout shell=1 direct=0 result=outcome-unknown",
            "sudo-sent=sudo -n sh -c 'systemctl restart nginx'",
            "raw-timeout shell=1 direct=0 result=outcome-unknown",
        ])
    }

    /// Read-only polls and listings keep their direct-channel fallback for a lost command, and only for that:
    /// an ordinary failure or a rejected credential is not retried.
    @Test(.timeLimit(.minutes(5)))
    func readOnlyCommandsKeepTheirFallback() throws {
        let lines = try Self.run(Self.readOnlyScenarios)
        Self.expect(lines, [
            "ro-timeout shell=1 direct=1 result=ok:direct-ok",
            "ro-session-closed shell=1 direct=1 result=ok:direct-ok",
            "ro-lost-status shell=1 direct=1 result=ok:direct-ok",
            "ro-failed-printf-output shell=1 direct=0 result=command-failed",
            "ro-auth shell=1 direct=0 result=auth-failed",
        ])
    }
}
