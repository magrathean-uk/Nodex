import Foundation
import Testing

/// Issues #8 and #16, and the lane B follow-ups D30 and D32: behaviour checks that compile the app's
/// own connection lifecycle (AppViewModel+Connection.swift whole, ServerMonitorSession,
/// FeaturePollCoordinator, and the lifecycle functions of the other AppViewModel files, cut from
/// their source by name) against a fake SSH client, fake remote reads and a fake row store.
/// Only stored state and collaborators outside the lifecycle are stand-ins, so a regression in the
/// app code turns these red.
struct ConnectionLifecycleRuntimeTests {
    /// The source of one declaration, from start through its matching closing brace.
    static func declaration(_ start: String, in path: String) throws -> String {
        let text = try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
        guard let range = text.range(of: start) else {
            throw SourceHarnessError.compileFailed("missing \(start) in \(path)")
        }
        let chars = Array(text[range.lowerBound...])
        var depth = 0
        var index = 0
        var inString = false
        var inLineComment = false
        var inBlockComment = false
        while index < chars.count {
            let char = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            if inLineComment {
                if char == "\n" { inLineComment = false }
            } else if inBlockComment {
                if char == "*" && next == "/" { inBlockComment = false; index += 1 }
            } else if inString {
                if char == "\\" { index += 1 } else if char == "\"" { inString = false }
            } else if char == "/" && next == "/" {
                inLineComment = true
            } else if char == "/" && next == "*" {
                inBlockComment = true
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return String(chars[0...index]) }
            }
            index += 1
        }
        throw SourceHarnessError.compileFailed("unbalanced \(start) in \(path)")
    }

    static let members: [(String, String)] = [
        ("Nodex/App/AppViewModel.swift", "var hostConfig: HostConfig {"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func sceneDidBecomeActive()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func sceneDidEnterBackground()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func selectServer("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func switchServerAndReconnect("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func updateServerFields("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func commitServerCredentials("),
        ("Nodex/App/AppViewModel+Helpers.swift", "private func didSaveServer("),
        ("Nodex/App/AppViewModel+Polling.swift", "func startPolling()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func pollLoop("),
        ("Nodex/App/AppViewModel+Polling.swift", "func performPollOnce()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func handlePollError("),
        ("Nodex/App/AppViewModel+Polling.swift", "func displayErrorMessage("),
        ("Nodex/App/AppViewModel+Polling.swift", "func refreshCapabilities()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func detectAndUpdateDistro()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func detectDistro(from"),
        ("Nodex/App/AppViewModel+Services.swift", "func startServicesPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func stopServicesPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func startAlertsPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func stopAlertsPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func refreshServices()"),
        ("Nodex/App/AppViewModel+Services.swift", "func refreshServicesForPolling()"),
        ("Nodex/App/AppViewModel+Docker.swift", "func startDockerPolling()"),
        ("Nodex/App/AppViewModel+Docker.swift", "func stopDockerPolling()"),
    ]

    static let types: [(String, String)] = [
        ("Nodex/Models/Stores/ServerPersistenceStore.swift", "enum ServerFieldChange"),
        ("Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift", "enum ServerReconnectPolicy"),
        ("Nodex/UI/Screens/Onboarding/ServerDraft.swift", "enum ServerInputNormalizer {"),
    ]

    static let output: Result<[String], any Error> = Result {
        let members = try Self.members.map { try declaration($0.1, in: $0.0) }.joined(separator: "\n\n")
        let types = try Self.types.map { try declaration($0.1, in: $0.0) }.joined(separator: "\n\n")
        let program = prelude + "\n" + types + "\n\nextension AppViewModel {\n" + members + "\n}\n" + scenarios
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/App/AppViewModel+Connection.swift",
                "Nodex/App/ServerMonitorSession.swift",
                "Nodex/App/FeaturePollScheduler.swift",
            ],
            program: program,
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

    /// #8 (1) and (5): after onboarding's optimistic connect, a changed key at the first poll stops the
    /// poll loop, the visible Services poll and any reconnect, keeps the message (so Retry is offered)
    /// and makes no attempt on return to the app; Retry resumes the Services poll.
    @Test(.timeLimit(.minutes(5)))
    func changedKeyAtTheFirstPollStopsEveryAutomaticAttempt() throws {
        try Self.expectLines([
            "gap1-state=Host key changed. Verify the fingerprint before reconnecting.",
            "gap1-poll-loop=stopped",
            "gap1-feature-polls=none",
            "gap1-reconnect=none",
            "gap1-attempts-after-return=0",
            "gap1-after-retry=connected polls=services",
        ])
    }

    /// #8: a changed key met by the Services poll (it also runs while the connection shows an error)
    /// stops everything as well, so the poll cannot raise the alert again every 30 seconds.
    @Test(.timeLimit(.minutes(5)))
    func changedKeyAtAServicesPollStopsEveryAutomaticAttempt() throws {
        try Self.expectLines([
            "svc-state=Host key changed. Verify the fingerprint before reconnecting.",
            "svc-everything=stopped",
        ])
    }

    /// #8 (2): no distro probe after a failed connect (it could raise a second prompt or alert beside
    /// the reconnect); it runs once after the first successful connection.
    /// D30: the reconnect retry uses the server as saved now, so a password moved to the other slot
    /// during the backoff connects instead of ending at "Connection lost".
    @Test(.timeLimit(.minutes(5)))
    func failedConnectSkipsDistroAndRetryUsesTheCurrentCredentialSlot() throws {
        try Self.expectLines([
            "gap2-distro-after-failed-connect=0",
            "d30-state=connected",
            "d30-retry-used=auth-alt-slot",
            "gap2-distro-after-connect=1",
        ])
    }

    /// #8 (3) and (5): with Auto-connect on, returning to the app after rejecting an unknown key, or after
    /// the reconnect met a changed key, makes no new attempt (no new prompt); an explicit Retry does.
    @Test(.timeLimit(.minutes(5)))
    func hostKeyRejectionWaitsForTheUsersRetry() throws {
        try Self.expectLines([
            "gap3-state=Host key not trusted. Tap to reconnect.",
            "gap3-attempts-after-return=1",
            "gap3-after-retry=connected attempts=2",
            "gap5-state=Host key changed. Verify the fingerprint before reconnecting.",
            "gap5-reconnect=stopped",
            "gap5-attempts=2",
        ])
    }

    /// #16 and #8 (4): feature polls a mounted tab asked for resume after background and foreground,
    /// after the background grace disconnect and Auto-connect, after Retry and after a server switch,
    /// without onAppear; they stop for good once the tab disappears.
    @Test(.timeLimit(.minutes(5)))
    func requestedFeaturePollsResumeWithoutOnAppear() throws {
        try Self.expectLines([
            "p16-start=docker,services",
            "p16-background=none",
            "p16-foreground=docker,services docker-polled-again=true",
            "p16-after-reconnect=docker,services",
            "p16-after-retry=docker,services",
            "p16-after-switch=docker,services",
            "p16-after-leaving=none",
        ])
    }

    /// D32: a detail-screen commit that changes the hostname clears the old host's capabilities (in
    /// memory and on the row), so the reconnect's first poll discovers the new host's runtime.
    /// Review 7 low 2: an unchanged distro detection saves nothing and republishes nothing.
    @Test(.timeLimit(.minutes(5)))
    func hostnameChangeRediscoversCapabilities() throws {
        try Self.expectLines([
            "d32-ready-after-commit=false",
            "d32-stored-after-commit=cleared",
            "d32-rediscovered-on=b.example",
            "d32-runtime=docker",
            "low2-surface-refreshes=0",
        ])
    }

    static let prelude = #"""
    import Darwin
    import Foundation
    import NodexCore
    import Observation
    import os

    enum SSHError: Error, LocalizedError, Sendable {
        case notImplemented
        case connectionFailed(String)
        case commandFailed(String)
        case authenticationFailed(String)
        case parseError(String)
        case timeout
        case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
        case hostKeyNotTrusted(host: String)
        var errorDescription: String? { "\(self)" }
    }
    enum AuthMethod: Equatable, Sendable {
        case password(keychainID: String)
        case keyFile(String)
        case keyData(keychainID: String)
        case none
    }
    enum DistroFamily: Equatable, Sendable { case debian, rhel, fedora, opensuse, suse, arch }
    struct ServerCapabilities: Equatable, Sendable {
        var isPodman = false
        var hasDocker = true
    }
    struct HostConfig: Equatable, Sendable {
        var id = UUID()
        var hostname = "a.example"
        var port = 22
        var username = "root"
        var authMethod: AuthMethod = .none
        var journalUseRoot = false
        var pollIntervalSeconds = 30
        var alertLookbackMinutes = 60
        var publicIPEnabled = false
        var distro: DistroFamily = .debian
        var capabilities: ServerCapabilities?
        var tmuxEnabled = false
        var tmuxSessionName: String?
    }
    enum ConnectionState: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case error(message: String)
    }
    enum ConnectionQuality { case unknown }
    enum HapticEvent { case warning }
    enum SSHCommand { case detectDistro }
    struct SSHDiagnostic {
        let userMessage: String
        static func from(_ error: Error) -> SSHDiagnostic { SSHDiagnostic(userMessage: "SSH connection failed.") }
    }
    struct SSHLogEntry {
        enum Direction { case error }
        init(timestamp: Date, direction: Direction, command: String, content: String, duration: TimeInterval, error: String?) {}
    }
    final class BackgroundSessionKeeper {
        static let shared = BackgroundSessionKeeper()
        func begin(_ onExpiry: @escaping () -> Void) {}
        func end() {}
    }
    extension Logger {
        static let connection = Logger(subsystem: "nodex.harness", category: "connection")
    }

    /// Saved Keychain items by ID.
    final class SecretIDs: @unchecked Sendable {
        var ids: Set<String> = []
        func hasSecret(id: String) -> Bool { ids.contains(id) }
    }
    enum AppCredentialStore { static let live = SecretIDs() }

    func keychainID(_ server: HostConfig) -> String {
        switch server.authMethod {
        case .password(let id), .keyData(let id): return id
        case .keyFile(let path): return path
        case .none: return ""
        }
    }

    /// Each new connection (executeDirect) takes the next scripted outcome, then fails as the real
    /// client does when the server's saved credential is gone. A connection attempt to a host with an
    /// unknown or changed key is what opens a trust prompt or mismatch alert in the app.
    actor FakeSSH {
        enum CommandChannel { case fast, ops }
        private var outcomes: [Error?] = []
        private(set) var directTargets: [HostConfig] = []
        private(set) var distroProbes = 0
        func script(_ next: [Error?]) { outcomes = next }
        func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval) async throws -> String {
            directTargets.append(server)
            if !outcomes.isEmpty, let error = outcomes.removeFirst() { throw error }
            guard AppCredentialStore.live.hasSecret(id: keychainID(server)) else {
                throw SSHError.authenticationFailed("saved credential missing")
            }
            return "ok"
        }
        func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval, channel: CommandChannel) async throws -> String {
            "ok"
        }
        func execute(on server: HostConfig, command: SSHCommand, timeout: TimeInterval, channel: CommandChannel) async throws -> String {
            distroProbes += 1
            return "ID=debian"
        }
        func disconnect(server: HostConfig) async {}
        func prewarmChannels(for server: HostConfig) async {}
    }

    /// The core poll and the Services poll take scripted outcomes; discovery reports Podman on
    /// a.example and Docker elsewhere.
    @MainActor final class FakeMonitoring {
        var pollOutcomes: [Error?] = []
        var servicesOutcomes: [Error?] = []
        private(set) var polls = 0
        private(set) var capabilityProbes: [String] = []
        func fastPoll(host: HostConfig) async throws {
            polls += 1
            if !pollOutcomes.isEmpty, let error = pollOutcomes.removeFirst() { throw error }
        }
        func fetchServices(host: HostConfig) async throws -> [String] {
            if !servicesOutcomes.isEmpty, let error = servicesOutcomes.removeFirst() { throw error }
            return ["sshd"]
        }
        func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
            capabilityProbes.append(host.hostname)
            return ServerCapabilities(isPodman: host.hostname == "a.example", hasDocker: true)
        }
        func fetchFastPollDirect(
            host: HostConfig, previousCPUSummary: Double?, previousNetDevRaw: String?
        ) async throws -> (Int, Double, Double?, Int, String, String) {
            throw SSHError.timeout
        }
        func fetchServicesDirect(host: HostConfig) async throws -> [String] { [] }
        func fetchPublicIPDirect(host: HostConfig) async throws -> String? { nil }
    }

    final class PollingState {
        var lastPublicIPUpdated: Date?
        var lastSlowPollDate: Date?
        var previousNetDevRaw: String?
        func reset() {}
    }

    /// Saved rows; the detail-screen commit keeps the writer-only fields as stored, as
    /// ServerPersistenceStore.commitCredentials does.
    @MainActor final class FakeServerStore {
        var servers: [HostConfig] = []
        func save() {}
        func update(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return false }
            for change in changes { change.apply(to: &servers[index]) }
            return true
        }
        func commitCredentials(_ server: HostConfig) -> Bool {
            guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return false }
            var row = server
            for change in ServerFieldChange.writerOnlyFields(of: servers[index]) { change.apply(to: &row) }
            servers[index] = row
            return true
        }
    }

    /// The stored state AppViewModel.swift declares, and the collaborators outside the lifecycle.
    @MainActor final class AppViewModel {
        let sshClient = FakeSSH()
        let monitoringService = FakeMonitoring()
        let pollingService = PollingState()
        let featurePollCoordinator = FeaturePollCoordinator()
        let monitorSession = ServerMonitorSession()
        let serverStore = FakeServerStore()
        var connectionState: ConnectionState = .disconnected
        var servers: [HostConfig] = []
        var selectedServerID: UUID?
        var services: [String] = ["seeded"]
        var servicesError: String?
        var lastServicesUpdated: Date?
        var lastUpdated: Date? = Date()
        var publicIP: String?
        var autoConnect = true
        var capabilities: ServerCapabilities?
        var capabilitiesReady = false
        var capabilityDetectionError: String?
        var connectionQuality: ConnectionQuality = .unknown
        var isReconnecting = false
        var reconnectAttempt = 0
        var journalUseRoot = false
        var pollTask: Task<Void, Never>?
        var pollTaskToken = UUID()
        var inFlightPollOnceTask: Task<Void, Error>?
        var inFlightPollOnceToken = UUID()
        var heartbeatTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
        var reconnectTaskToken = UUID()
        var connectionAttemptToken = UUID()
        var seedTask: Task<Void, Never>?
        var seedTaskToken = UUID()
        var servicesSeedTask: Task<Void, Never>?
        var servicesSeedTaskToken = UUID()
        var publicIPTask: Task<Void, Never>?
        var publicIPTaskToken = UUID()
        var networkStreamTask: Task<Void, Never>?
        var pendingDisconnectTeardownTask: Task<Void, Never>?
        var pendingDisconnectTeardownToken = UUID()
        var backgroundDisconnectTask: Task<Void, Never>?
        var isSceneActive = true
        var consecutiveFailures = 0
        let maxConsecutiveFailures = 5
        let maxReconnectAttempts = 10
        var isManuallyDisconnected = false
        var distroDetectionAttempted = false
        var previousCPUSummary: Double?
        var lastFastPollDate: Date?
        var latencyHistory: [TimeInterval] = []
        var hasConnectedOnce = false
        var isDemoMode = false
        static let demoServerConfig = HostConfig(hostname: "demo.example")
        static let backgroundGraceSeconds: TimeInterval = 45
        static func createDefaultServer() -> HostConfig { HostConfig() }
        var configuredPollInterval: TimeInterval { 2 }

        var featureRuns: [ServerMonitorFeature: Int] = [:]
        var surfaceRefreshes = 0
        func refreshAlertsForPolling() async -> FeaturePollCoordinator.PollResult {
            featureRuns[.alerts, default: 0] += 1
            return .success()
        }
        func refreshDockerForPolling() async -> FeaturePollCoordinator.PollResult {
            featureRuns[.docker, default: 0] += 1
            return .success()
        }
        func pollOnce() async throws { try await monitoringService.fastPoll(host: hostConfig) }
        func pollDemoOnce() async {}
        func startHeartbeat() {}
        func stopNetworkStreaming() async {}
        func resetLiveData() {}
        func reconcileBackgroundAlertsWhenConnected() {}
        func scheduleBackgroundHealthCheck() {}
        func updateSystemSurfaceCatalog() { surfaceRefreshes += 1 }
        func updateServiceShortcutCatalog(for id: UUID, services: [String]) {}
        func appendSSHLog(_ entry: SSHLogEntry) {}
        func applyFastPollResult(
            for serverID: UUID, snapshot: Int, cpuSummary: Double, tempReading: Double?,
            diskstatsRaw: String, netDevRaw: String, fastStart: Date
        ) async {}
        func triggerHaptic(_ event: HapticEvent) {}
    }
    """#

    static let scenarios = #"""

    let refused = SSHError.connectionFailed("refused")
    let changedKey = SSHError.hostKeyMismatch(host: "a.example", oldFingerprint: "SHA256:old", newFingerprint: "SHA256:new")
    let rejectedKey = SSHError.hostKeyNotTrusted(host: "a.example")

    @MainActor func makeModel(_ tag: String) -> AppViewModel {
        let model = AppViewModel()
        let server = HostConfig(authMethod: .password(keychainID: "auth-\(tag)"))
        AppCredentialStore.live.ids.insert("auth-\(tag)")
        model.serverStore.servers = [server]
        model.servers = [server]
        model.selectedServerID = server.id
        return model
    }
    @MainActor func pause(_ milliseconds: UInt64 = 150) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }
    @MainActor func waitFor(_ seconds: Double, _ condition: @MainActor () async -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return }
            await pause(20)
        }
    }
    @MainActor func state(_ model: AppViewModel) -> String {
        switch model.connectionState {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .disconnected: return "disconnected"
        case .error(let message): return message
        }
    }
    @MainActor func polls(_ model: AppViewModel) -> String {
        let features = model.featurePollCoordinator.activeFeatures.map(\.rawValue).sorted()
        return features.isEmpty ? "none" : features.joined(separator: ",")
    }
    @MainActor func attempts(_ model: AppViewModel) async -> Int { await model.sshClient.directTargets.count }

    @MainActor func onboardingFirstPoll() async {
        let model = makeModel("onboard")
        model.startServicesPolling()  // ServicesView.onAppear
        model.monitoringService.pollOutcomes = [changedKey]
        await model.connect(assumeConnected: true, preservePrefetch: true)  // ContentGate after onboarding
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        print("gap1-state=\(state(model))")
        print("gap1-poll-loop=\(model.pollTask == nil ? "stopped" : "running")")
        print("gap1-feature-polls=\(polls(model))")
        print("gap1-reconnect=\(model.reconnectTask == nil ? "none" : "scheduled")")
        let before = await attempts(model)
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap1-attempts-after-return=\(await attempts(model) - before)")
        await model.retryConnection()
        await pause()
        print("gap1-after-retry=\(state(model)) polls=\(polls(model))")
    }

    @MainActor func servicesPollMeetsChangedKey() async {
        let model = makeModel("svc")
        await model.connect()
        model.startServicesPolling()
        model.monitoringService.servicesOutcomes = [changedKey]
        _ = await model.refreshServicesForPolling()  // the Services poll's next run
        await pause()
        print("svc-state=\(state(model))")
        let stopped = model.pollTask == nil && model.featurePollCoordinator.activeFeatures.isEmpty
        print("svc-everything=\(stopped ? "stopped" : "running")")
    }

    @MainActor func failedConnectThenSlotMove() async {
        let model = makeModel("slot")
        await model.sshClient.script([refused])
        await model.connect()
        await pause()
        print("gap2-distro-after-failed-connect=\(await model.sshClient.distroProbes)")
        // Settings: the same password re-entered moves it to the other slot during the backoff.
        var moved = model.hostConfig
        moved.authMethod = .password(keychainID: "auth-alt-slot")
        AppCredentialStore.live.ids.insert("auth-alt-slot")
        _ = model.commitServerCredentials(moved)
        AppCredentialStore.live.ids.remove("auth-slot")
        await waitFor(4) { model.connectionState == .connected }
        await pause()
        let retries = await model.sshClient.directTargets.dropFirst().map(keychainID)
        print("d30-state=\(state(model))")
        print("d30-retry-used=\(retries.joined(separator: ","))")
        print("gap2-distro-after-connect=\(await model.sshClient.distroProbes)")
    }

    @MainActor func rejectedKeyThenReturn() async {
        let model = makeModel("reject")
        await model.sshClient.script([rejectedKey])
        await model.connect()
        print("gap3-state=\(state(model))")
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap3-attempts-after-return=\(await attempts(model))")
        await model.retryConnection()
        await pause()
        print("gap3-after-retry=\(state(model)) attempts=\(await attempts(model))")
    }

    @MainActor func changedKeyDuringReconnect() async {
        let model = makeModel("rekey")
        await model.sshClient.script([refused, changedKey])
        await model.connect()
        await waitFor(4) { await attempts(model) >= 2 }
        await pause()
        print("gap5-state=\(state(model))")
        print("gap5-reconnect=\(model.reconnectTask == nil && !model.isReconnecting ? "stopped" : "running")")
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap5-attempts=\(await attempts(model))")
    }

    @MainActor func featurePollsResume() async {
        let model = makeModel("tabs")
        await model.connect()
        model.startServicesPolling()  // ServicesView.onAppear
        model.startDockerPolling()  // DockerView.onAppear (polls at once)
        await pause()
        print("p16-start=\(polls(model))")
        model.sceneDidEnterBackground()
        print("p16-background=\(polls(model))")
        let dockerRuns = model.featureRuns[.docker, default: 0]
        model.sceneDidBecomeActive()
        await pause()
        print("p16-foreground=\(polls(model)) docker-polled-again=\(model.featureRuns[.docker, default: 0] > dockerRuns)")
        // The background grace ends: disconnect, then Auto-connect on return.
        model.sceneDidEnterBackground()
        model.disconnect(markManual: false, preservePrefetch: true)
        model.sceneDidBecomeActive()
        await pause()
        print("p16-after-reconnect=\(polls(model))")
        await model.retryConnection()
        await pause()
        print("p16-after-retry=\(polls(model))")
        let other = HostConfig(hostname: "b.example", authMethod: .password(keychainID: "auth-tabs2"))
        AppCredentialStore.live.ids.insert("auth-tabs2")
        model.serverStore.servers.append(other)
        model.servers = model.serverStore.servers
        await model.switchServerAndReconnect(other.id)
        await pause()
        print("p16-after-switch=\(polls(model))")
        model.stopServicesPolling()  // the tabs disappear
        model.stopDockerPolling()
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("p16-after-leaving=\(polls(model))")
    }

    @MainActor func hostnameChange() async {
        let model = makeModel("caps")
        await model.connect()
        await waitFor(2) { model.capabilitiesReady }
        let probes = model.monitoringService.capabilityProbes.count
        var edited = model.hostConfig
        edited.hostname = "b.example"
        _ = model.commitServerCredentials(edited)  // the detail screen's leave
        print("d32-ready-after-commit=\(model.capabilitiesReady)")
        print("d32-stored-after-commit=\(model.serverStore.servers[0].capabilities == nil ? "cleared" : "kept")")
        await waitFor(2) { model.monitoringService.capabilityProbes.count > probes }
        await pause()
        print("d32-rediscovered-on=\(model.monitoringService.capabilityProbes.dropFirst(probes).joined(separator: ","))")
        print("d32-runtime=\(model.hostConfig.capabilities?.isPodman == true ? "podman" : "docker")")
    }

    @MainActor func unchangedDistro() async {
        let model = makeModel("distro")
        let before = model.surfaceRefreshes
        await model.detectAndUpdateDistro()  // reports debian, as saved
        print("low2-surface-refreshes=\(model.surfaceRefreshes - before)")
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
        print("harness-timeout")
        exit(3)
    }
    Task { @MainActor in
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await onboardingFirstPoll() }
            group.addTask { await servicesPollMeetsChangedKey() }
            group.addTask { await failedConnectThenSlotMove() }
            group.addTask { await rejectedKeyThenReturn() }
            group.addTask { await changedKeyDuringReconnect() }
            group.addTask { await featurePollsResume() }
            group.addTask { await hostnameChange() }
            group.addTask { await unchangedDistro() }
        }
        exit(0)
    }
    dispatchMain()
    """#
}
