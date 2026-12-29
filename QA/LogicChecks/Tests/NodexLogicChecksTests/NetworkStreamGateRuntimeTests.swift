import Foundation
import Testing

/// D42 (lane D review, low 1): the Network tab's live stream goes through the view model's gated client like
/// every other remote call, so a server held for a rejected credential or host key opens no connection; and a
/// rejected credential or host key ends the stream instead of offering the credential again every 2-3 s.
/// Compiles the app's AppViewModel.startNetworkStreaming and stopNetworkStreaming (cut by name from
/// AppViewModel+Helpers.swift, so the stream subscribes and starts in the app's order), NetworkMonitorService
/// (cut from Stores.swift) and the gate (ServerMonitorSession.swift) against a fake transport that counts every
/// stream it opens, after the hold check the gate hands it, as SSHClient.resolveConnection does.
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
            private(set) var streamHosts: [UUID] = []
            private var failure: Error?
            func fail(with error: Error?) { failure = error }
            func executeStream(on server: HostConfig, command: String) async throws -> AsyncThrowingStream<String, Error> {
                try HostKeyHoldCheck.verify()
                streamsOpened += 1
                streamHosts.append(server.id)
                if let failure { throw failure }
                return AsyncThrowingStream { $0.finish() }
            }
            func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String? = nil) async throws -> String { "" }
            func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String?, passwordIsTyped: Bool) async throws -> String { "" }
            func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10, channel: CommandChannel = .ops) async throws -> String { "" }
            func execute(on server: HostConfig, rawCommand: String, input: String, timeout: TimeInterval = 10) async throws -> String { "" }
            func executeDirect(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10) async throws -> String { "" }
            func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String { "" }
            func primeSudoTicket(on server: HostConfig, password: String, passwordIsTyped: Bool, channel: CommandChannel = .ops) async throws {}
            func prewarmChannels(for server: HostConfig) async {}
            func roundTrip(for server: HostConfig) async -> TimeInterval? { nil }
            func disconnect(server: HostConfig) async {}
            func commandMetricsSnapshot() -> [CommandMetricSample] { [] }
            func getCachedSudoPassword(for server: HostConfig) async -> String? { nil }
            func clearCachedSudoPassword(for server: HostConfig) async {}
            func sudoRejected(_ password: String, for server: HostConfig) async -> Bool { false }
        }

        enum ConnectionState: Equatable, Sendable {
            case disconnected, connecting, connected
            case error(message: String)
        }

        /// The view-model state startNetworkStreaming reads and writes; the stream logic is the app's own.
        @MainActor
        final class AppViewModel {
            let sshClient: HostKeyGatedSSHClient
            let networkMonitor = NetworkMonitorService()
            var hostConfig: HostConfig
            var connectionState: ConnectionState = .connected
            var network: [NetworkInterfaceSample] = []
            var isNetworkStreaming = false
            var networkStreamServerID: UUID?
            var networkStreamScreens = PollOwnerSet()
            var lastNetworkFrameAt: Date?
            var networkStreamRequestedAt: Date?
            var isDemoMode = false
            var networkStreamTask: Task<Void, Never>?
            var networkStreamToken = UUID()
            var stops: [(serverID: UUID, error: Error)] = []
            init(sshClient: HostKeyGatedSSHClient, hostConfig: HostConfig) {
                self.sshClient = sshClient
                self.hostConfig = hostConfig
            }
            @discardableResult
            func stopForHostKeyFailure(_ error: Error, serverID: UUID) -> Bool {
                stops.append((serverID, error))
                return true
            }
            func mayApplyResult(for serverID: UUID) -> Bool { serverID == hostConfig.id }
        }

        """#

    static let scenarios = #"""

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
            let vm: AppViewModel
        }

        let serverA = HostConfig(hostname: "a.example")
        let serverB = HostConfig(hostname: "b.example")
        func name(_ id: UUID?) -> String { id == serverA.id ? "A" : id == serverB.id ? "B" : "none" }

        /// What the interface list held before a demo stream starts: the one whose rates the demo makes up, without
        /// rates yet, and one that it does not mention.
        let demoInterface = NetworkInterfaceSample(
            id: "eth0", name: "eth0", ipv4: "192.0.2.10", ipv6: "2001:db8::10", rxBytesPerSec: nil, txBytesPerSec: nil,
            rxTotalBytes: 1_234, txTotalBytes: 567, isUp: true, isDefaultRoute: true, speed: "1000", linkState: .up)
        let otherInterface = NetworkInterfaceSample(
            id: "wg0", name: "wg0", ipv4: "198.51.100.10", ipv6: nil, rxBytesPerSec: 3, txBytesPerSec: 4,
            rxTotalBytes: 89, txTotalBytes: 10, isUp: false, isDefaultRoute: false, speed: nil, linkState: .down)

        /// Whether the demo gave its interface a rate in both directions and changed nothing else in the list.
        @MainActor
        func describeDemoInterfaces(_ vm: AppViewModel) -> String {
            guard let shown = vm.network.first(where: { $0.id == demoInterface.id }) else { return "missing" }
            let seed = demoInterface
            let onlyRatesChanged = NetworkInterfaceSample(
                id: seed.id, name: seed.name, ipv4: seed.ipv4, ipv6: seed.ipv6,
                rxBytesPerSec: shown.rxBytesPerSec, txBytesPerSec: shown.txBytesPerSec,
                rxTotalBytes: seed.rxTotalBytes, txTotalBytes: seed.txTotalBytes, isUp: seed.isUp,
                isDefaultRoute: seed.isDefaultRoute, speed: seed.speed, linkState: seed.linkState)
            return "received=\((shown.rxBytesPerSec ?? 0) > 0) sent=\((shown.txBytesPerSec ?? 0) > 0) "
                + "rest-unchanged=\(vm.network == [onlyRatesChanged, otherInterface])"
        }

        /// Starts the live stream for server A through the app's own startNetworkStreaming. `switchTo` selects
        /// another server before the queued start runs, as a server switch does.
        @MainActor
        func start(_ label: String, hold: SSHError? = nil, streamFails failure: Error?, switchTo other: HostConfig? = nil, demo: Bool = false)
            async -> Run
        {
            let base = SSHClient()
            await base.fail(with: failure)
            let gate = HostKeyGatedSSHClient(base: base)
            if let hold { gate.hold(serverA.id, after: hold) }
            let vm = AppViewModel(sshClient: gate, hostConfig: serverA)
            vm.isDemoMode = demo
            if demo { vm.network = [demoInterface, otherInterface] }
            vm.startNetworkStreaming()
            if let other { vm.hostConfig = other }
            return Run(label: label, base: base, vm: vm)
        }

        let runs = [
            await start("credential-held", hold: .authenticationFailed("rejected"), streamFails: nil),
            await start("hostkey-held", hold: .hostKeyMismatch(host: "a.example", oldFingerprint: "a", newFingerprint: "b"), streamFails: nil),
            await start("rejected-credential", streamFails: SSHError.authenticationFailed("rejected")),
            await start("untrusted-key", streamFails: SSHError.hostKeyNotTrusted(host: "a.example")),
            await start("dropped-connection", streamFails: SSHError.connectionFailed("reset")),
            await start("demo", streamFails: nil, demo: true),
        ]
        let switched = await start("server-switch", streamFails: SSHError.authenticationFailed("rejected"), switchTo: serverB)
        // The stream waits 2 s before it opens another connection: 3.5 s shows whether it did.
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        for run in runs {
            let opened = await run.base.streamsOpened
            let stopped = describe(run.vm.stops.last?.error)
            let streaming = run.vm.isNetworkStreaming ? "on" : "ended"
            print("\(run.label) opened=\(opened) stopped=\(stopped) streaming=\(streaming)")
            print("\(run.label) retried=\(opened >= 2)")
            print("\(run.label) readings=\(run.vm.lastNetworkFrameAt != nil)")
            if run.vm.isDemoMode { print("\(run.label) rates \(describeDemoInterfaces(run.vm))") }
            await run.vm.stopNetworkStreaming()
        }
        let streamed = await switched.base.streamHosts
        print("server-switch stream=\(name(streamed.first)) stop=\(name(switched.vm.stops.first?.serverID))")

        // A failed poll or a visit to another app stops the stream; only the user ends it.
        let kept = await start("kept", streamFails: nil, demo: true)
        await kept.vm.stopNetworkStreaming()
        let interrupted = kept.vm.isNetworkStreaming
        kept.vm.resumeNetworkStreaming()
        let resumed = kept.vm.isNetworkStreaming
        await kept.vm.stopNetworkStreaming()
        kept.vm.hostConfig = serverB
        kept.vm.resumeNetworkStreaming()
        let onOtherServer = kept.vm.isNetworkStreaming
        kept.vm.hostConfig = serverA
        kept.vm.startNetworkStreaming()
        await kept.vm.endNetworkStreaming()
        kept.vm.resumeNetworkStreaming()
        print("kept interrupted=\(interrupted) resumed=\(resumed) other-server=\(onOtherServer) after-end=\(kept.vm.isNetworkStreaming)")
        // Two windows show the Network tab. One changes its tab and then the other does, in either order; the root
        // view of the window that leaves asks before its screen has let go.
        for order in [["one", "two"], ["two", "one"]] {
            let shared = await start("windows", streamFails: nil, demo: true)
            for screen in order { shared.vm.networkStreamScreenAppeared(screen) }
            var states: [Bool] = []
            for screen in order {
                await shared.vm.endUnseenNetworkStreaming()
                await shared.vm.networkStreamScreenDisappeared(screen)
                states.append(shared.vm.isNetworkStreaming)
            }
            shared.vm.resumeNetworkStreaming()
            print("windows \(order[0]) first=\(states[0]) last=\(states[1]) resumed=\(shared.vm.isNetworkStreaming)")
        }
        // Stop ends the stream for both windows. A connection that comes back does not turn it on again.
        let stopped = await start("stopped", streamFails: nil, demo: true)
        stopped.vm.networkStreamScreenAppeared("one")
        stopped.vm.networkStreamScreenAppeared("two")
        await stopped.vm.endNetworkStreaming()
        stopped.vm.resumeNetworkStreaming()
        print("windows stop=\(stopped.vm.isNetworkStreaming)")
        // A demo screen that forgot to simulate its reading asks for the made-up host.
        let demoBase = SSHClient()
        var demoRefused = false
        do {
            _ = try await HostKeyGatedSSHClient(base: demoBase)
                .executeStream(on: HostConfig(hostname: DemoServer.hostname), command: "cat /proc/net/dev")
        } catch {
            demoRefused = true
        }
        print("demo-gate refused=\(demoRefused) opened=\(await demoBase.streamsOpened)")
        """#

    /// `edit` changes the view model's stream code first, for a check that a test notices the change.
    static func run(
        prelude: String, scenarios: String, edit: (String) throws -> String = { $0 }
    ) throws -> [String] {
        let monitor = try ConnectionLifecycleRuntimeTests.declaration(
            "actor NetworkMonitorService {", in: "Nodex/Models/Stores/Stores.swift")
        let sample = try ConnectionLifecycleRuntimeTests.declaration(
            "struct NetworkInterfaceSample: Identifiable, Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let viewModel = try [
            "func startNetworkStreaming() {", "func stopNetworkStreaming() async {",
            "func runDemoNetworkStream(", "func applyNetworkStreamRates(",
            "func endNetworkStreaming() async {", "func resumeNetworkStreaming() {",
            "func networkStreamScreenAppeared(", "func networkStreamScreenDisappeared(", "func endUnseenNetworkStreaming()",
        ].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/App/AppViewModel+Helpers.swift")
        }
        let streamCode = try edit(viewModel.joined(separator: "\n\n"))
        let error = try ConnectionLifecycleRuntimeTests.declaration(
            "enum SSHError: Error, LocalizedError, Sendable {", in: "Nodex/Services/SSH/Client/SSHAbstractions.swift")
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/ServerMonitorSession.swift", "Nodex/App/FeaturePollScheduler.swift"],
            program: prelude + SourceHarness.waitUntil + error + "\n" + monitor + "\n" + sample + "\n\nextension AppViewModel {\n"
                + streamCode + "\n}\n" + scenarios,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let output: Result<[String], any Error> = Result { try run(prelude: prelude, scenarios: scenarios) }

    /// The real NetworkMonitorService with a pause inside updates() until the scenario releases it and half a second
    /// more, counting any monitor started after a stop. A check that does not wait for the start itself comes too early.
    /// It replaces the view model's monitor for the stop-during-subscribe run.
    static let barrier = #"""

        actor MonitorWithStartBarrier {
            let actual = NetworkMonitorService()
            var subscriber: CheckedContinuation<Void, Never>?
            var didStop = false
            var startsAfterStop = 0

            func updates() async -> AsyncStream<[String: (rx: Int64, tx: Int64)]> {
                let stream = await actual.updates()
                await withCheckedContinuation { subscriber = $0 }
                // In a task of its own: the caller is cancelled by now, which would end a sleep here at once.
                await Task { try? await Task.sleep(nanoseconds: 500_000_000) }.value
                return stream
            }

            func startMonitoring(
                host: HostConfig,
                client: HostKeyGatedSSHClient,
                onStop: @escaping @Sendable (Error) async -> Void
            ) async {
                if didStop { startsAfterStop += 1 }
                await actual.startMonitoring(host: host, client: client, onStop: onStop)
            }

            func stopMonitoring() async {
                await actual.stopMonitoring()
                didStop = true
            }

            func releaseSubscriber() {
                subscriber?.resume()
                subscriber = nil
            }
        }

        let base = SSHClient()
        let vm = AppViewModel(sshClient: HostKeyGatedSSHClient(base: base), hostConfig: HostConfig())
        vm.startNetworkStreaming()
        let monitor = vm.networkMonitor
        await waitUntil("the stream asks for updates") { await monitor.subscriber != nil }
        // Stop forgets the task, so it is kept here to wait for its end.
        guard let startTask = vm.networkStreamTask else { fatalError("the start left no task") }
        await vm.stopNetworkStreaming()
        await monitor.releaseSubscriber()
        var startEnded = false
        Task { @MainActor in
            await startTask.value
            startEnded = true
        }
        await waitUntil("the stopped start ends") { startEnded }
        let starts = await monitor.startsAfterStop
        let streams = await base.streamsOpened
        print("stop-during-subscribe streaming=\(vm.isNetworkStreaming) starts-after-stop=\(starts) streams=\(streams)")
        await vm.stopNetworkStreaming()
        """#

    static func stopDuringSubscribe(edit: (String) throws -> String = { $0 }) throws -> [String] {
        let original = "let networkMonitor = NetworkMonitorService()"
        guard prelude.contains(original) else { throw SourceHarnessError.compileFailed("prelude monitor moved") }
        return try run(
            prelude: prelude.replacingOccurrences(of: original, with: "let networkMonitor = MonitorWithStartBarrier()"),
            scenarios: barrier,
            edit: edit
        )
    }

    static func expectLines(_ expected: [String]) throws {
        let lines = try output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// The user's request outlives an interruption, but neither a server switch nor the user's own stop.
    @Test(.timeLimit(.minutes(5)))
    func interruptedStreamGoesOnForItsServer() throws {
        try Self.expectLines(["kept interrupted=false resumed=true other-server=false after-end=false"])
    }

    /// The stream goes on until the last window has left the Network tab, and the user's Stop ends it at once.
    @Test(.timeLimit(.minutes(5)))
    func theStreamLastsUntilTheLastWindowLeaves() throws {
        try Self.expectLines([
            "windows one first=true last=false resumed=false",
            "windows two first=true last=false resumed=false",
            "windows stop=false",
        ])
    }

    /// A server held for a rejected credential or a changed key: starting the live stream opens no connection,
    /// and the view model's stream ends at once instead of asking the gate again every 2 s.
    @Test(.timeLimit(.minutes(5)))
    func heldServerOpensNoStream() throws {
        try Self.expectLines([
            "credential-held opened=0 stopped=held streaming=ended",
            "hostkey-held opened=0 stopped=held streaming=ended",
        ])
    }

    /// D46 medium 6: a start queued for server A and run after the user selected B still streams A, so the
    /// stream and its rejection callback name the same server.
    @Test(.timeLimit(.minutes(5)))
    func queuedStartKeepsItsServer() throws {
        try Self.expectLines(["server-switch stream=A stop=A"])
    }

    /// A rejected credential or an untrusted key ends the stream after the one connection that met it, and
    /// the error goes to the view model (which holds the server). A dropped connection still retries.
    @Test(.timeLimit(.minutes(5)))
    func rejectedCredentialOrKeyEndsTheStream() throws {
        try Self.expectLines([
            "rejected-credential opened=1 stopped=authenticationFailed streaming=ended",
            "untrusted-key opened=1 stopped=hostKey streaming=ended",
            "dropped-connection retried=true",
        ])
    }

    /// Demo mode makes its live rates up: the demo server does not exist, so nothing is opened for it. The rates reach
    /// the interface that they name, and the rest of the list stays as it was.
    @Test(.timeLimit(.minutes(5)))
    func demoStreamShowsReadingsWithoutAConnection() throws {
        try Self.expectLines([
            "demo opened=0 stopped=none streaming=on", "demo readings=true",
            "demo rates received=true sent=true rest-unchanged=true",
        ])
    }

    /// The safeguard behind every demo screen: the gate refuses the demo host, whatever asks for it.
    @Test(.timeLimit(.minutes(5)))
    func theGateNeverDialsTheDemoHost() throws {
        try Self.expectLines(["demo-gate refused=true opened=0"])
    }

    /// D48 medium 3: Stop while a Start awaits its subscription. When the Start resumes it starts no monitor, so
    /// no stream opens on the server while the app shows streaming off.
    @Test(.timeLimit(.minutes(5)))
    func stopDuringSubscribeStartsNoMonitor() throws {
        let lines = try Self.stopDuringSubscribe()
        let expected = "stop-during-subscribe streaming=false starts-after-stop=0 streams=0"
        #expect(lines.contains(expected), "missing \(expected) in \(lines)")
    }

    /// The check above notices a monitor that starts late: the same run without the app's guard after the subscription.
    @Test(.timeLimit(.minutes(5)))
    func lateStartAfterStopIsNoticed() throws {
        let stopGuard = "guard !Task.isCancelled, networkStreamToken == token else { return }"
        let lines = try Self.stopDuringSubscribe { code in
            guard code.contains(stopGuard) else { throw SourceHarnessError.compileFailed("the guard after the subscription moved") }
            return code.replacingOccurrences(of: stopGuard, with: "")
        }
        let expected = "stop-during-subscribe streaming=false starts-after-stop=1 "
        #expect(lines.contains { $0.hasPrefix(expected) }, "missing \(expected)in \(lines)")
    }
}
