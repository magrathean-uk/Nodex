import Foundation
import Testing

/// D42 (lane D review, low 1): the Network tab's live stream goes through the view model's gated client like
/// every other remote call, so a server held for a rejected credential or host key opens no connection; and a
/// rejected credential or host key ends the stream instead of offering the credential again every 2-3 s.
/// Compiles the app's NetworkMonitorService (cut by name from Stores.swift) and the gate
/// (ServerMonitorSession.swift) against a fake transport that counts every stream it opens, after the hold check
/// the gate hands it, as SSHClient.resolveConnection does.
struct NetworkStreamGateRuntimeTests {
    static let prelude = #"""
        import Foundation
        import NodexCore
        import Observation
        import os

        struct HostConfig: Sendable {
            var id = UUID()
            var hostname = "a.example"
        }
        enum SSHCommand { case detectDistro }
        protocol RemoteCommandExecutor: Sendable {}
        extension Logger {
            static let network = Logger(subsystem: "nodex.harness", category: "network")
        }

        /// The transport behind the gate. Each stream it opens is a new connection offering the saved
        /// credential; it fails with the scripted error, or delivers one frame and ends (the remote loop died).
        actor SSHClient {
            enum CommandChannel { case fast, ops, logs }
            private(set) var streamsOpened = 0
            private var failure: Error?
            func fail(with error: Error?) { failure = error }
            func executeStream(on server: HostConfig, command: String) async throws -> AsyncThrowingStream<String, Error> {
                try HostKeyHoldCheck.verify()
                streamsOpened += 1
                if let failure { throw failure }
                return AsyncThrowingStream { $0.finish() }
            }
            func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String? = nil) async throws -> String { "" }
            func execute(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10, channel: CommandChannel = .ops) async throws -> String { "" }
            func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10, channel: CommandChannel = .ops) async throws -> String { "" }
            func executeDirect(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10) async throws -> String { "" }
            func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String { "" }
            func executeWithSudo(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10, channel: CommandChannel = .ops) async throws -> String { "" }
            func primeSudoTicket(on server: HostConfig, password: String, channel: CommandChannel = .ops) async throws {}
            func prewarmChannels(for server: HostConfig) async {}
            func disconnect(server: HostConfig) async {}
            func commandMetricsSnapshot() -> [CommandMetricSample] { [] }
            func cacheSudoPassword(for server: HostConfig, password: String) async {}
            func getCachedSudoPassword(for server: HostConfig) async -> String? { nil }
        }

        """#

    static let scenarios = #"""

        actor Stops {
            var error: Error?
            func record(_ error: Error) { self.error = error }
        }
        actor Flag {
            var value = false
            func set() { value = true }
        }

        func describe(_ error: Error?) -> String {
            guard let error else { return "none" }
            if error is HostKeyHoldRefusal { return "held" }
            switch error as? SSHError {
            case .authenticationFailed?: return "authenticationFailed"
            case .hostKeyMismatch?, .hostKeyNotTrusted?: return "hostKey"
            default: return "other:\(error)"
            }
        }

        struct Run {
            let label: String
            let base: SSHClient
            let monitor: NetworkMonitorService
            let stops: Stops
            let finished: Flag
        }

        /// Starts the live stream for a server through the gate, as AppViewModel.startNetworkStreaming does.
        func start(_ label: String, hold: SSHError? = nil, streamFails failure: Error?) async -> Run {
            let base = SSHClient()
            await base.fail(with: failure)
            let gate = HostKeyGatedSSHClient(base: base)
            let host = HostConfig()
            if let hold { gate.hold(host.id, after: hold) }
            let monitor = NetworkMonitorService()
            let stops = Stops()
            let finished = Flag()
            let updates = await monitor.updates()
            Task {
                for await _ in updates {}
                await finished.set()
            }
            await monitor.startMonitoring(host: host, client: gate) { error in await stops.record(error) }
            return Run(label: label, base: base, monitor: monitor, stops: stops, finished: finished)
        }

        let runs = [
            await start("credential-held", hold: .authenticationFailed("rejected"), streamFails: nil),
            await start("hostkey-held", hold: .hostKeyMismatch(host: "a.example", oldFingerprint: "a", newFingerprint: "b"), streamFails: nil),
            await start("rejected-credential", streamFails: SSHError.authenticationFailed("rejected")),
            await start("untrusted-key", streamFails: SSHError.hostKeyNotTrusted(host: "a.example")),
            await start("dropped-connection", streamFails: SSHError.connectionFailed("reset")),
        ]
        // The stream waits 2 s before it opens another connection: 3.5 s shows whether it did.
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        for run in runs {
            let opened = await run.base.streamsOpened
            let stopped = describe(await run.stops.error)
            let finished = await run.finished.value ? "finished" : "open"
            print("\(run.label) opened=\(opened) stopped=\(stopped) updates=\(finished)")
            print("\(run.label) retried=\(opened >= 2)")
            await run.monitor.stopMonitoring()
        }
        """#

    static let output: Result<[String], any Error> = Result {
        let monitor = try ConnectionLifecycleRuntimeTests.declaration(
            "actor NetworkMonitorService {", in: "Nodex/Models/Stores/Stores.swift")
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: "Nodex/Services/SSH/Client/SSHAbstractions.swift")
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/ServerMonitorSession.swift", "Nodex/App/FeaturePollScheduler.swift"],
            program: prelude + "\n" + error + "\n" + monitor + "\n" + scenarios,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static func expectLines(_ expected: [String]) throws {
        let lines = try output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// A server held for a rejected credential or a changed key: starting the live stream opens no connection,
    /// and the stream ends at once instead of asking the gate again every 2 s.
    @Test(.timeLimit(.minutes(5)))
    func heldServerOpensNoStream() throws {
        try Self.expectLines([
            "credential-held opened=0 stopped=held updates=finished",
            "hostkey-held opened=0 stopped=held updates=finished",
        ])
    }

    /// A rejected credential or an untrusted key ends the stream after the one connection that met it, and
    /// the error goes to the view model (which holds the server). A dropped connection still retries.
    @Test(.timeLimit(.minutes(5)))
    func rejectedCredentialOrKeyEndsTheStream() throws {
        try Self.expectLines([
            "rejected-credential opened=1 stopped=authenticationFailed updates=finished",
            "untrusted-key opened=1 stopped=hostKey updates=finished",
            "dropped-connection retried=true",
        ])
    }
}
