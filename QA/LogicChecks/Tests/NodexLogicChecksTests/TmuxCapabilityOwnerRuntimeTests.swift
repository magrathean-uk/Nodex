import Foundation
import Testing

/// Issue #214: enabling the tmux workspace reads the capabilities of one server, and the user may leave that server
/// before the answer. Compiles the app's real setTmuxWorkspaceEnabled, capability check, guidance and field saves
/// (cut by name) with the real server models, against a capability reader that holds each answer, a client that
/// records each command and a store in memory. `disconnect`, `connect` and `goToBackground` are stand-ins for what they
/// do to the state read here; `onlyADisconnectRenewsTheTeardownToken` checks that the app's own do the same.
struct TmuxCapabilityOwnerRuntimeTests {
    static let helpers = "Nodex/App/AppViewModel+Helpers.swift"
    static let connection = "Nodex/App/AppViewModel+Connection.swift"
    static let models = "Nodex/Models/Models.swift"

    static let prelude = #"""
        import NodexCore

        enum HapticEvent { case warning }

        @MainActor
        final class ServerPersistenceStore {
            var servers: [HostConfig] = []
            func save() {}
            func update(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
                guard let index = servers.firstIndex(where: { $0.id == id }) else { return false }
                for change in changes { change.apply(to: &servers[index]) }
                return true
            }
        }

        /// Withholds the answer of every check until `answer` gives it, by host name.
        @MainActor
        final class CapabilityReader {
            private var waiting: [String: CheckedContinuation<ServerCapabilities, any Error>] = [:]
            func isWaiting(_ host: String) -> Bool { waiting[host] != nil }
            func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
                try await withCheckedThrowingContinuation { waiting[host.hostname] = $0 }
            }
            func answer(_ host: String, _ result: Result<ServerCapabilities, any Error>) {
                waiting.removeValue(forKey: host)!.resume(with: result)
            }
        }

        @MainActor
        final class SSHClient {
            enum CommandChannel { case ops }
            var held: Set<UUID> = []
            var sent: [String] = []
            var duringCommand: (() -> Void)?
            func isHeld(_ id: UUID) -> Bool { held.contains(id) }
            func execute(
                on server: HostConfig, rawCommand: String, timeout: TimeInterval, channel: CommandChannel
            ) async throws -> String {
                sent.append(server.hostname)
                duringCommand?()
                return ""
            }
        }

        @MainActor
        final class AppViewModel {
            static let demoServerConfig = AppViewModel.createDefaultServer()
            static func createDefaultServer() -> HostConfig { makeServer("default.example") }
            let serverStore = ServerPersistenceStore()
            let monitoringService = CapabilityReader()
            let sshClient = SSHClient()
            var servers: [HostConfig] = []
            var selectedServerID: UUID?
            var connectionState: ConnectionState = .disconnected
            var connectionAttemptToken = UUID()
            var pendingDisconnectTeardownToken = UUID()
            var capabilities: ServerCapabilities?
            var capabilitiesReady = false
            var capabilityDetectionError: String?
            var capabilitiesCheck: (token: UUID, serverID: UUID, task: Task<Void, Never>)?
            var capabilitiesCheckInFlight: Bool { capabilitiesCheck != nil }
            var isDemoMode = false
            var hasSudoAccess = true
            func didSaveServer(from previous: HostConfig) {}
            func updateSystemSurfaceCatalog() {}
            func triggerHaptic(_ event: HapticEvent) {}

            func cancelAllTasks() {
                connectionAttemptToken = UUID()
                capabilitiesCheck?.task.cancel()
                capabilitiesCheck = nil
            }
            func disconnect() {
                cancelAllTasks()
                pendingDisconnectTeardownToken = UUID()
                capabilities = nil
                capabilitiesReady = false
                capabilityDetectionError = nil
                connectionState = .disconnected
            }
            func connect() {
                connectionAttemptToken = UUID()
                connectionState = .connected
            }
            /// The session stays open for the grace time.
            func goToBackground() { cancelAllTasks() }
        }

        """#

    static let members: [(String, String)] = [
        ("Nodex/App/AppViewModel.swift", "var hostConfig: HostConfig {"),
        ("Nodex/App/AppViewModel.swift", "var capabilityGuidance: CapabilityGuidance {"),
        ("Nodex/App/AppViewModel.swift", "var dockerCapabilitiesKnown: Bool {"),
        ("Nodex/App/AppViewModel+Polling.swift", "func refreshCapabilities()"),
        (connection, "func mayApplyResult("),
        (connection, "func resetCapabilitiesIfTargetChanged("),
        (helpers, "func selectServer("),
        (helpers, "func updateServerFields("),
        (helpers, "func tmuxSessionName("),
        (helpers, "func setTmuxWorkspaceEnabled("),
    ]

    static let types: [(String, String)] = [
        (models, "enum AuthMethod: "), (models, "enum DistroFamily: "), (models, "enum PackageManager: "),
        (models, "struct HostConfig: "), (models, "struct ServerCapabilities: "), (models, "enum ConnectionState: "),
        (models, "enum QuickActionResult: "),
        ("Nodex/Models/Stores/ServerPersistenceStore.swift", "enum ServerFieldChange"),
        ("Nodex/Services/SSH/Client/SSHRuntimeTypes.swift", "struct SSHServerID:"),
        ("Nodex/Services/SSH/Client/SSHRuntimePolicy.swift", "enum TmuxWorkspacePolicy {"),
    ]

    static let scenarios = #"""
        @MainActor func makeServer(_ host: String) -> HostConfig {
            HostConfig(
                id: UUID(), displayName: host, hostname: host, port: 22, username: "ops",
                authMethod: .password(keychainID: host), pollIntervalSeconds: 2, alertLookbackMinutes: 60)
        }
        func facts(_ host: String, tmux: Bool) -> ServerCapabilities {
            ServerCapabilities(kernel: host, hasSystemctl: true, hasSensors: tmux, hasNvme: true, tmuxWorks: tmux)
        }
        struct ReadFailed: LocalizedError { var errorDescription: String? { "read failed" } }

        /// A is connected and its facts are known; the user has just switched on its tmux workspace.
        @MainActor final class Scene {
            let model = AppViewModel()
            let a = makeServer("a.example")
            let b = makeServer("b.example")
            private var enabling: Task<QuickActionResult, Never>!

            init() async {
                model.serverStore.servers = [a, b]
                model.servers = [a, b]
                model.selectedServerID = a.id
                model.connect()
                enabling = Task { await model.setTmuxWorkspaceEnabled(true, expectedServerID: a.id) }
                await waitUntil("A was asked") { self.model.monitoringService.isWaiting("a.example") }
            }

            /// The regular check of the selected server, up to its answer.
            func check(_ host: String) async -> Task<Void, Never> {
                let check = Task { await model.refreshCapabilities() }
                await waitUntil("\(host) was asked") { self.model.monitoringService.isWaiting(host) }
                return check
            }
            func finish(_ check: Task<Void, Never>, _ host: String) async {
                model.monitoringService.answer(host, .success(facts(host, tmux: true)))
                await check.value
            }
            func switchToB(ready: Bool = true) async {
                model.selectServer(b.id)
                model.connect()
                if ready { await finish(await check("b.example"), "b.example") }
            }
            func edit(_ change: (inout HostConfig) -> Void) {
                change(&model.serverStore.servers[0])
                model.servers = model.serverStore.servers
            }
            func answer(tmux: Bool) async { await answer(.success(facts("a.example", tmux: tmux))) }
            func answer(_ result: Result<ServerCapabilities, any Error>, cancelled: Bool = false) async {
                if cancelled { enabling.cancel() }
                model.monitoringService.answer("a.example", result)
                switch await enabling.value {
                case .success: outcome = "ok"
                case .failure(let message): outcome = message
                default: outcome = "other"
                }
            }
            private var outcome = "none"

            func show(_ label: String) {
                let guidance = model.capabilityGuidance
                let missing = guidance.missingPackages.joined(separator: "+")
                let rows = model.servers.map {
                    "\($0.displayName)/\($0.hostname):caps=\($0.capabilities?.kernel ?? "nil"),tmux=\($0.tmuxEnabled),poll=\($0.pollIntervalSeconds)"
                }
                print("\(label): \(outcome)")
                print("\(label): shared=\(model.capabilities?.kernel ?? "nil") ready=\(model.capabilitiesReady) \(guidance.status) missing=[\(missing)] containers=\(model.dockerCapabilitiesKnown)")
                print("\(label): \(rows.joined(separator: " "))")
                print("\(label): sent=\(model.sshClient.sent) stored=\(model.servers == model.serverStore.servers)")
            }
        }

        @MainActor func scene(_ label: String, _ steps: (Scene) async -> Void) async {
            let scene = await Scene()
            await steps(scene)
            scene.show(label)
        }

        await scene("stay-available") { await $0.answer(tmux: true) }
        await scene("stay-unavailable") { await $0.answer(tmux: false) }
        await scene("stay-failed") { await $0.answer(.failure(ReadFailed())) }
        await scene("stay-cancelled") { await $0.answer(.success(facts("a.example", tmux: true)), cancelled: true) }
        await scene("switch-unavailable") { await $0.switchToB(); await $0.answer(tmux: false) }
        await scene("switch-available") { await $0.switchToB(); await $0.answer(tmux: true) }
        await scene("switch-failed") { await $0.switchToB(); await $0.answer(.failure(ReadFailed())) }
        await scene("switch-cancelled") { await $0.switchToB(); await $0.answer(.failure(CancellationError()), cancelled: true) }
        await scene("early") { scene in
            await scene.switchToB(ready: false)
            let check = await scene.check("b.example")
            await scene.answer(tmux: false)
            scene.show("early-pending")
            await scene.finish(check, "b.example")
        }
        await scene("held") { $0.model.sshClient.held = [$0.a.id]; await $0.answer(tmux: true) }
        await scene("disconnected") { $0.model.disconnect(); await $0.answer(tmux: true) }
        await scene("reconnected") { $0.model.disconnect(); $0.model.connect(); await $0.answer(tmux: true) }
        await scene("background") { $0.model.goToBackground(); await $0.answer(tmux: true) }
        await scene("lost") { $0.model.connectionState = .error(message: "lost"); await $0.answer(tmux: true) }
        await scene("renamed") { scene in
            scene.edit { $0.displayName = "renamed"; $0.pollIntervalSeconds = 30 }
            await scene.answer(tmux: true)
        }
        await scene("moved") { scene in
            scene.edit { $0.hostname = "new.example" }
            scene.model.resetCapabilitiesIfTargetChanged(from: scene.a, to: scene.model.hostConfig)
            scene.model.disconnect()
            scene.model.connect()
            await scene.finish(await scene.check("new.example"), "new.example")
            await scene.answer(tmux: true)
        }
        await scene("deleted") { scene in
            scene.model.serverStore.servers.removeFirst()
            scene.model.servers = scene.model.serverStore.servers
            await scene.switchToB()
            await scene.answer(tmux: false)
        }
        await scene("switch-during-command") { scene in
            scene.model.sshClient.duringCommand = {
                scene.model.selectServer(scene.b.id)
                scene.model.connect()
            }
            await scene.answer(tmux: true)
        }
        """#

    static let output: Result<[String], any Error> = Result {
        let types = try Self.types.map { try ConnectionLifecycleRuntimeTests.declaration($0.1, in: $0.0) }
        let members = try Self.members.map { try ConnectionLifecycleRuntimeTests.declaration($0.1, in: $0.0) }
        let program =
            prelude + types.joined(separator: "\n\n") + SourceHarness.waitUntil + "\nextension AppViewModel {\n"
            + members.joined(separator: "\n\n") + "\n}\n" + scenarios
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    static func expectLines(_ label: String, _ expected: [String]) throws {
        let lines = try output.get().filter { $0.hasPrefix("\(label): ") }
        #expect(lines == expected.map { "\(label): \($0)" })
    }

    static let refused = "The connection changed. The tmux workspace was not enabled."
    static let unavailable = "tmux is not available. Install tmux, then try again."
    static let sharedB = "shared=b.example ready=true complete missing=[] containers=true"
    static let rowB = "b.example/b.example:caps=b.example,tmux=false,poll=2"
    static let untouchedB = "b.example/b.example:caps=nil,tmux=false,poll=2"

    @Test(.timeLimit(.minutes(5)))
    func withoutASwitchTheAnswerIsPublishedAndSaved() throws {
        try Self.expectLines("stay-available", [
            "ok", "shared=a.example ready=false pending missing=[] containers=true",
            "a.example/a.example:caps=a.example,tmux=true,poll=2 \(Self.untouchedB)", #"sent=["a.example"] stored=true"#,
        ])
        try Self.expectLines("stay-unavailable", [
            Self.unavailable, "shared=a.example ready=false pending missing=[] containers=true",
            "a.example/a.example:caps=a.example,tmux=false,poll=2 \(Self.untouchedB)", "sent=[] stored=true",
        ])
        // A short trip to the home screen keeps the session, so the answer still belongs to it.
        try Self.expectLines("background", [
            "ok", "shared=a.example ready=false pending missing=[] containers=true",
            "a.example/a.example:caps=a.example,tmux=true,poll=2 \(Self.untouchedB)", #"sent=["a.example"] stored=true"#,
        ])
        // The rename and the interval saved during the check stay.
        try Self.expectLines("renamed", [
            "ok", "shared=a.example ready=false pending missing=[] containers=true",
            "renamed/a.example:caps=a.example,tmux=true,poll=30 \(Self.untouchedB)", #"sent=["a.example"] stored=true"#,
        ])
    }

    /// B's facts, readiness and guidance stay B's whatever A answers; A's own row still gets its answer.
    @Test(.timeLimit(.minutes(5)))
    func aLateAnswerStaysOutOfTheNextServersGuidance() throws {
        try Self.expectLines("switch-unavailable", [
            Self.unavailable, Self.sharedB, "a.example/a.example:caps=a.example,tmux=false,poll=2 \(Self.rowB)",
            "sent=[] stored=true",
        ])
        for (label, message) in [("switch-available", Self.refused), ("switch-failed", "read failed")] {
            try Self.expectLines(label, [
                message, Self.sharedB, "a.example/a.example:caps=nil,tmux=false,poll=2 \(Self.rowB)", "sent=[] stored=true",
            ])
        }
        let cancelled = try Self.output.get().filter { $0.hasPrefix("switch-cancelled: ") }
        #expect(cancelled.contains("switch-cancelled: \(Self.sharedB)"), "\(cancelled)")
        #expect(cancelled.contains("switch-cancelled: sent=[] stored=true"), "\(cancelled)")
        // The other order: A answers while B's check still runs.
        try Self.expectLines("early-pending", [
            Self.unavailable, "shared=nil ready=false pending missing=[] containers=false",
            "a.example/a.example:caps=a.example,tmux=false,poll=2 \(Self.untouchedB)", "sent=[] stored=true",
        ])
        try Self.expectLines("early", [
            Self.unavailable, Self.sharedB, "a.example/a.example:caps=a.example,tmux=false,poll=2 \(Self.rowB)",
            "sent=[] stored=true",
        ])
        // A deleted server does not come back.
        try Self.expectLines("deleted", [Self.unavailable, Self.sharedB, Self.rowB, "sent=[] stored=true"])
        // The session was made before the switch, so A's row says so.
        try Self.expectLines("switch-during-command", [
            "ok", "shared=nil ready=false pending missing=[] containers=false",
            "a.example/a.example:caps=a.example,tmux=true,poll=2 \(Self.untouchedB)", #"sent=["a.example"] stored=true"#,
        ])
    }

    /// The session command would open a connection of its own, so it goes out only on the one the check ran on.
    @Test(.timeLimit(.minutes(5)))
    func noCommandFollowsOnceTheConnectionChanged() throws {
        let rows = "a.example/a.example:caps=nil,tmux=false,poll=2 \(Self.untouchedB)"
        for label in ["held", "disconnected", "reconnected", "stay-cancelled"] {
            try Self.expectLines(label, [
                Self.refused, "shared=nil ready=false pending missing=[] containers=false", rows, "sent=[] stored=true",
            ])
        }
        // The connection was lost, not left: the facts still hold, but nothing is sent.
        try Self.expectLines("lost", [
            Self.refused, "shared=a.example ready=false pending missing=[] containers=false", rows, "sent=[] stored=true",
        ])
        try Self.expectLines("stay-failed", [
            "read failed", "shared=nil ready=false pending missing=[] containers=false", rows, "sent=[] stored=true",
        ])
        // The facts of the old address stay off the new one.
        try Self.expectLines("moved", [
            Self.refused, "shared=new.example ready=true complete missing=[] containers=true",
            "a.example/new.example:caps=new.example,tmux=false,poll=2 \(Self.untouchedB)", "sent=[] stored=true",
        ])
    }

    /// What the stand-ins assume of the app's own.
    @Test
    func onlyADisconnectRenewsTheTeardownToken() throws {
        func body(_ start: String, in path: String = Self.connection) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        #expect(try body("func disconnect(").contains("cancelAllTasks()"))
        #expect(try body("func disconnect(").contains("resetConnectionState("))
        #expect(try body("func disconnect(").contains("scheduleDisconnectTeardown(for: target)"))
        #expect(try body("func scheduleDisconnectTeardown(").contains("pendingDisconnectTeardownToken = token"))
        #expect(try body("func sceneDidEnterBackground()", in: Self.helpers).contains("{ cancelAllTasks() }"))
        // Nothing else schedules a teardown or renews its token.
        let source = try SourceHarness.text(Self.connection)
        #expect(source.components(separatedBy: "scheduleDisconnectTeardown(").count == 3)
        #expect(source.components(separatedBy: "pendingDisconnectTeardownToken = ").count == 2)
    }
}
