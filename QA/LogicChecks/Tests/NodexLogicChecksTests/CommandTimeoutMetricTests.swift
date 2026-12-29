import Foundation
import Testing

/// Issue #273: the diagnostics count a timeout by the type of the error. A command that ended with an error carries
/// its output, and a server's own "timed out" there is no lost answer. This runs the app's execute functions and its
/// recordCommandMetric (cut by name from RealSSHExecutor.swift) against the fake shell of CommandFallbackRuntimeTests.
struct CommandTimeoutMetricTests {
    @Test(.timeLimit(.minutes(5)))
    func onlyALostAnswerCountsAsATimeout() throws {
        let stub =
            "func recordCommandMetric(for server: HostConfig, label: String, started: Date, output: String?, error: Error?, fallbackUsed: Bool) {}"
        let base = CommandFallbackRuntimeTests.self
        #expect(base.prelude.components(separatedBy: stub).count == 2, "the stand-in moved: update this test")
        let record = try ConnectionLifecycleRuntimeTests.declaration(
            "private func recordCommandMetric(", in: base.executor)
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: base.abstractions)
        let channel = try ConnectionLifecycleRuntimeTests.declaration(
            "extension SSHClient.CommandChannel {", in: base.abstractions)
        let execute = try base.declarations(
            "func execute(\n        on server: HostConfig,\n        rawCommand: String,", in: base.executor)
        let recorder = """
            private var commandMetricsRecorder = CommandMetricsRecorder(maxEntries: 200)
            func takeSamples() -> [CommandMetricSample] {
                defer { commandMetricsRecorder = CommandMetricsRecorder(maxEntries: 200) }
                return commandMetricsRecorder.recent
            }
            """
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/Services/SSH/Client/SSHRuntimePolicy.swift"],
            program: base.prelude.replacingOccurrences(of: stub, with: recorder + "\n" + record) + "\n" + error
                + "\n" + channel + "\nextension SSHClient {\n" + execute.joined(separator: "\n\n") + "\n}\n" + Self.scenarios,
            linkNodexCore: true
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "typed timeout: samples=1 timeouts=1",
            "network timeout: samples=1 timeouts=1",
            "lost connection: samples=1 timeouts=1",
            "failed command: samples=1 timeouts=0",
            "failed sudo: samples=1 timeouts=0",
            "unreadable answer: samples=1 timeouts=0",
            "closed shell: samples=1 timeouts=0",
            "success: samples=1 timeouts=0",
        ])
    }

    private static let scenarios = #"""

        struct NetworkError: LocalizedError { var errorDescription: String? { "read: Operation timed out (errno: 60)" } }
        let client = SSHClient()
        let host = HostConfig()
        func scenario(_ label: String, _ failure: Error?) async {
            await client.script(failure)
            _ = try? await client.execute(on: host, rawCommand: "systemctl restart demo", timeout: 10)
            let samples = await client.takeSamples()
            print("\(label): samples=\(samples.count) timeouts=\(CommandMetricsSummary(samples).timeoutCount)")
        }
        await scenario("typed timeout", SSHError.timeout)
        await scenario("network timeout", NetworkError())
        await scenario("lost connection", SSHError.connectionFailed("Connection Timed Out: no answer"))
        await scenario("failed command", SSHError.commandFailed("Exit 1: Job for demo.service failed: timed out"))
        await scenario("failed sudo", SudoRefusal(failure: .other, output: "sudo: ldap query timed out"))
        await scenario("unreadable answer", SSHError.parseError("line 1: timed out"))
        await scenario("closed shell", SSHError.connectionFailed("Shell session closed"))
        await scenario("success", nil)
        """#
}
