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
        let text = try SourceHarness.text(path)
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

    static func run(_ scenarios: String, withCallers: Bool = false) throws -> [String] {
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: abstractions)
        let channel = try ConnectionLifecycleRuntimeTests.declaration(
            "extension SSHClient.CommandChannel {", in: abstractions)
        let members =
            try declarations("func execute(\n        on server: HostConfig,\n        rawCommand: String,", in: executor)
            + declarations("func execute(\n        on server: HostConfig,\n        plan: RemoteCommandPlan,", in: executor)
        var program = prelude + "\n" + error + "\n" + channel + "\n\nextension SSHClient {\n"
            + members.joined(separator: "\n\n") + "\n}\n"
        var sources = ["Nodex/Services/SSH/Client/SSHRuntimePolicy.swift"]
        if withCallers {
            let remoteChannel = try ConnectionLifecycleRuntimeTests.declaration(
                "extension RemoteCommandChannel {", in: abstractions)
            let callers = try Self.callers.map {
                try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Stores/Stores.swift")
            }
            let runtimes = try ConnectionLifecycleRuntimeTests.declaration(
                "extension HostConfig {", in: "Nodex/Models/Stores/Stores.swift")
            program += remoteChannel + "\n" + runtimes + "\n" + callerPrelude + "\nextension MonitoringService {\n"
                + callers.joined(separator: "\n\n") + "\n}\n"
            sources.append("Nodex/Services/SSH/Parsers/SSHCommands.swift")
        }
        let output = try SourceHarness.run(
            sourceFiles: sources,
            program: program + harness + scenarios,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The app's MonitoringService reads (cut by name from Stores.swift) over the same SSHClient, so the plan
    /// each one builds (its privilege, any sudo in its command text, its read-only flag) decides the fallback.
    static let callers = [
        "func fetchCapabilities(host: HostConfig)",
        "func fetchSupportBundleBase64(",
        "private func journalPlan(",
        "func fetchRecentLogs(",
        "func fetchServiceJournal(",
        "func fetchServiceDetails(",
        "func fetchLogExplorer(",
        "func fetchDockerStats(",
    ]

    static let callerPrelude = #"""
        struct JournalReading: Sendable {}
        struct DockerContainerStats: Sendable {}
        enum Parsers {
            static func parseCapabilities(from raw: String) -> ServerCapabilities { ServerCapabilities() }
            static func parseJournal(from raw: String) throws -> JournalReading { JournalReading() }
            static func parseDockerStats(raw: String) -> [DockerContainerStats] { [] }
        }
        actor MonitoringService {
            let sshClient: SSHClient
            init(sshClient: SSHClient) { self.sshClient = sshClient }
        }

        """#

    /// Each read loses its command on the shell (a timeout). The plans are built by the app's own callers.
    static let callerScenarios = #"""
        let monitor = MonitoringService(sshClient: client)
        var rootUser = host
        rootUser.username = "root"
        func lost(_ label: String, _ call: (SSHClient) async throws -> String) async {
            await scenario(label, shellFails: SSHError.timeout, call)
        }
        await lost("capabilities") { _ in _ = try await monitor.fetchCapabilities(host: host); return "parsed" }
        await lost("support-bundle") { _ in try await monitor.fetchSupportBundleBase64(host: host, includeDocker: true) }
        let stats = RemoteCommandPlan.shell("docker stats --no-stream", timeout: 15, privilege: .sudo, readOnly: true)
        await lost("sudo-plan") { try await $0.execute(on: host, plan: stats) }
        await lost("root-sudo-plan") { try await $0.execute(on: rootUser, plan: stats) }
        await lost("sudo-docker-stats") { _ in _ = try await monitor.fetchDockerStats(host: host, access: .sudo(password: nil)); return "parsed" }
        await lost("root-recent-logs") { _ in
            _ = try await monitor.fetchRecentLogs(host: host, minutesBack: 30, useRoot: true)
            return "parsed"
        }
        await lost("root-service-journal") { _ in
            _ = try await monitor.fetchServiceJournal(host: host, serviceName: "nginx.service", lines: 50, useRoot: true)
            return "parsed"
        }
        await lost("root-service-details") { _ in
            _ = try await monitor.fetchServiceDetails(host: host, serviceName: "nginx.service", useRoot: true)
            return "parsed"
        }
        await lost("root-log-explorer") { _ in
            try await monitor.fetchLogExplorer(host: host, request: LogExplorerRequest(minutesBack: 30, lines: 100), useRoot: true)
        }
        await lost("user-service-journal") { _ in
            _ = try await monitor.fetchServiceJournal(host: host, serviceName: "nginx.service", lines: 50, useRoot: false)
            return "parsed"
        }
        await lost("user-docker-stats") { _ in _ = try await monitor.fetchDockerStats(host: host, access: .loginUser); return "parsed" }
        """#

    /// sudo keeps its ticket per terminal, so the password goes to the shell that runs the read.
    static let journalPasswordScenarios = #"""
        let monitor = MonitoringService(sshClient: client)
        await client.requireSudoPassword()
        _ = try await monitor.fetchRecentLogs(host: host, minutesBack: 30, useRoot: true, sudoPassword: "hunter2")
        _ = try await monitor.fetchServiceJournal(
            host: host, serviceName: "nginx.service", lines: 50, useRoot: true, sudoPassword: "hunter2")
        _ = try await monitor.fetchLogExplorer(
            host: host, request: LogExplorerRequest(minutesBack: 30, lines: 100), useRoot: true, sudoPassword: "hunter2")
        let primed = await client.primed
        print("primed=\(primed.joined(separator: " "))")
        print("read=\(await client.shellChannels.joined(separator: " "))")
        let sent = await client.shellSends
        let wrapped = sent.filter { $0.hasPrefix("sudo -n sh -c ") }.count
        let leaked = sent.contains { $0.contains("hunter2") }
        print("sent=\(sent.count) wrapped=\(wrapped) leaked=\(leaked)")
        """#

    /// Journal access must survive a new connection: every root read brings the password to its own shell.
    @Test(.timeLimit(.minutes(5)))
    func rootJournalReadsUnlockSudoOnTheirOwnShell() throws {
        Self.expect(try Self.run(Self.journalPasswordScenarios, withCallers: true), [
            "primed=ops:hunter2 ops:hunter2 logs:hunter2",
            "read=ops ops logs",
            "sent=3 wrapped=3 leaked=false",
        ])
    }

    static let callerLines: Result<[String], any Error> = Result {
        try run(callerScenarios, withCallers: true)
    }

    static let prelude = #"""
        import Foundation
        import NodexCore

        struct ServerCapabilities: Sendable {
            var dockerNeedsSudo = false
            var isPodman = false
        }
        struct HostConfig: Sendable {
            var id = UUID()
            var username = "admin"
            var capabilities: ServerCapabilities? = nil
        }
        struct SSHServerID: Hashable, Sendable {
            let id: UUID
            init(_ server: HostConfig) { id = server.id }
        }
        struct PTYCommandResult {
            let output: String
            let exitCode: Int
            var unstrippedOutput: String? = nil
        }
        enum HostKeyHoldCheck { static func verify() throws {} }

        /// The shell runner SSHClient keeps per channel: it hands each command to the client's fake shell.
        struct FakeRunner {
            let client: SSHClient
            let channel: SSHClient.CommandChannel
            func run(command: String, timeout: TimeInterval) async throws -> String {
                try await client.shellRun(command, on: channel)
            }
        }

        /// SSHClient's collaborators outside its execute functions: a shell runner that fails with the scripted
        /// error, a direct exec channel that answers, and the sudo ticket check. Every send is recorded.
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            private(set) var shellSends: [String] = []
            /// The channel of each entry in `shellSends`.
            private(set) var shellChannels: [String] = []
            private(set) var directSends: [String] = []
            let sudoSessions = SudoSessionCache()
            /// While set, sudo has no ticket and takes any password; each one taken is recorded with its channel.
            var sudoAsksForPassword = false
            private(set) var primed: [String] = []
            func requireSudoPassword() { sudoAsksForPassword = true }
            private var shellFailure: Error?
            func script(_ failure: Error?) {
                shellFailure = failure
                shellSends = []
                shellChannels = []
                directSends = []
            }
            func shellRun(_ command: String, on channel: CommandChannel) throws -> String {
                shellSends.append(command)
                shellChannels.append("\(channel)")
                if let shellFailure { throw shellFailure }
                return "shell-ok"
            }
            func runner(for server: HostConfig, channel: CommandChannel) async throws -> FakeRunner {
                FakeRunner(client: self, channel: channel)
            }
            func authFailureError(for server: HostConfig) -> SSHError? { nil }
            func resetRunner(_ failed: FakeRunner, for server: HostConfig, channel: CommandChannel) async {}
            func resolveConnection(for server: HostConfig) async throws -> Int { 0 }
            func runDirectCommand(_ command: String, using connection: Int, timeout: TimeInterval) async throws -> String {
                directSends.append(command)
                return "direct-ok"
            }
            func recordCommandMetric(for server: HostConfig, label: String, started: Date, output: String?, error: Error?, fallbackUsed: Bool) {}
            func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String {
                directSends.append(rawCommand)
                return "direct-ok"
            }
            /// The sudo ticket check (`sudo -n true`) and the password line; neither is a send of the action.
            func executeWithStatus(
                on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
                channel: CommandChannel = .ops, input: String? = nil, readOnly: Bool = false
            ) async throws -> PTYCommandResult {
                if let input {
                    primed.append("\(channel):\(input)")
                    return PTYCommandResult(output: "", exitCode: 0)
                }
                return PTYCommandResult(output: "", exitCode: sudoAsksForPassword ? 1 : 0)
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
            let plan = RemoteCommandPlan.shell("systemctl restart nginx", timeout: 30, privilege: .sudo)
            return try await $0.execute(on: host, plan: plan, sudoPassword: "pw")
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

    /// D46 blockers 1 and 2: capability discovery (its tmux probe creates and kills a session) and the support
    /// bundle (it writes a remote directory and archive) change the server, so a lost run is not sent again.
    @Test(.timeLimit(.minutes(5)))
    func stateChangingProbesNeverFallBack() throws {
        Self.expect(try Self.callerLines.get(), [
            "capabilities shell=1 direct=0 result=outcome-unknown",
            "support-bundle shell=1 direct=0 result=outcome-unknown",
        ])
    }

    /// D46 blocker 3: a privileged command never falls back, also for a root login. The root journal, service-journal,
    /// service-detail and log explorer reads are such plans; the same reads without root keep their fallback.
    @Test(.timeLimit(.minutes(5)))
    func privilegedReadsNeverFallBack() throws {
        Self.expect(try Self.callerLines.get(), [
            "sudo-plan shell=1 direct=0 result=outcome-unknown",
            "root-sudo-plan shell=1 direct=0 result=outcome-unknown",
            "sudo-docker-stats shell=1 direct=0 result=outcome-unknown",
            "root-recent-logs shell=1 direct=0 result=outcome-unknown",
            "root-service-journal shell=1 direct=0 result=outcome-unknown",
            "root-service-details shell=1 direct=0 result=outcome-unknown",
            "root-log-explorer shell=1 direct=0 result=outcome-unknown",
            "user-service-journal shell=1 direct=1 result=ok:parsed",
            "user-docker-stats shell=1 direct=1 result=ok:parsed",
        ])
    }
}
