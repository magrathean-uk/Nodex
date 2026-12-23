import Foundation
import NodexCore

struct ServerMonitorSessionSnapshot: Equatable, Sendable {
    let serverID: UUID?
    let activeFeatures: Set<ServerMonitorFeature>
    let featureSnapshots: [ServerMonitorFeature: FeaturePollSnapshot]
    let connectedAt: Date?
    let lastUpdated: Date?
    let lastServicesUpdated: Date?
}

@MainActor
@Observable
final class ServerMonitorSession {
    private(set) var serverID: UUID?
    private(set) var connectedAt: Date?
    private(set) var activeFeatures: Set<ServerMonitorFeature> = []
    /// Feature polls a mounted screen asked for (onAppear) and has not given up (onDisappear).
    /// Cancelling their tasks on background, reconnect, retry or a server switch keeps these, so
    /// startPolling() can restart them: TabView keeps a tab mounted and does not run its onAppear
    /// again (#16).
    private(set) var requestedFeatures: Set<ServerMonitorFeature> = []

    func bind(to server: HostConfig) {
        if serverID != server.id {
            serverID = server.id
            connectedAt = nil
            activeFeatures.removeAll()
        }
    }

    func markConnected(at date: Date = .now) {
        if connectedAt == nil {
            connectedAt = date
        }
    }

    func markDisconnected() {
        connectedAt = nil
        activeFeatures.removeAll()
    }

    func setActiveFeatures(_ features: Set<ServerMonitorFeature>) {
        activeFeatures = features
    }

    func requestFeature(_ feature: ServerMonitorFeature) {
        requestedFeatures.insert(feature)
    }

    func withdrawFeature(_ feature: ServerMonitorFeature) {
        requestedFeatures.remove(feature)
    }

    func snapshot(
        featureSnapshots: [ServerMonitorFeature: FeaturePollSnapshot],
        lastUpdated: Date?,
        lastServicesUpdated: Date?
    ) -> ServerMonitorSessionSnapshot {
        ServerMonitorSessionSnapshot(
            serverID: serverID,
            activeFeatures: activeFeatures,
            featureSnapshots: featureSnapshots,
            connectedAt: connectedAt,
            lastUpdated: lastUpdated,
            lastServicesUpdated: lastServicesUpdated
        )
    }
}

/// A call the host-key hold turned away (D35): the server is held, or a hold was set while the call
/// was out, so whatever it brought back is discarded. It shows the hold's message (its host-key error's),
/// but it is not a new host-key failure: a catch handler never holds again, invalidates a connection
/// attempt or cancels a Retry for it.
struct HostKeyHoldRefusal: LocalizedError, Sendable {
    let hostKeyError: SSHError

    var errorDescription: String? { hostKeyError.errorDescription }
}

/// The hold check the gate hands the transport for one call (D35). SSHClient consults it immediately
/// before it opens a connection or sends a command, so a call the gate admitted before a hold makes no
/// contact after it. Calls that do not come through the gate carry none.
enum HostKeyHoldCheck {
    @TaskLocal static var current: (@Sendable () throws -> Void)?
    /// The gate's hold for the call's server, which the trust adapter runs on the main actor when the user
    /// rejects its key, whatever became of the connection that asked (D40).
    @TaskLocal static var userRejected: (@MainActor @Sendable (SSHError) -> Void)?

    static func verify() throws {
        try current?()
    }
}

/// The view model's one path to a server (D34). AppViewModel.sshClient is this client and
/// MonitoringService runs on it, so every fetch, refresh, feature poll, heartbeat, probe and action
/// reaches the host through here. A server whose host key was rejected or changed is held: a call for
/// it is refused before it starts, the transport checks again at its point of contact, and an answer
/// that comes back after a hold was set is discarded (HostKeyHoldRefusal), so no screen, poll or later
/// step of a refresh can raise another trust prompt or mismatch alert (#8). Only the user's Connect or
/// Retry for the server releases a hold (connect(releasingHoldFor:)), just before its own attempt,
/// whose handshake is the trust flow. The presenter and the main-actor apply sites enforce what the user
/// sees on top of this (D36): HostKeyPromptCenter shows no alert or prompt for a held host, and
/// AppViewModel.mayApplyResult drops a held server's late result.
final class HostKeyGatedSSHClient: RemoteCommandExecutor, @unchecked Sendable {
    /// A server's latest hold: its host-key error, whether it still stands, and how many holds were set
    /// so far (a call admitted under an older count is discarded, even after a release).
    private struct Hold {
        var error: SSHError
        var isActive: Bool
        var generation: Int
    }

    let base: SSHClient
    /// The view model's decision for a key the user rejects at a trust prompt during one of these calls (D40).
    @MainActor var onUserRejectedKey: (@MainActor (UUID, SSHError) -> Void)?
    private let lock = NSLock()
    private var holds: [UUID: Hold] = [:]

    init(base: SSHClient) {
        self.base = base
    }

    /// Holds the server whose request met `error` (a rejected or changed key, or a rejected credential).
    func hold(_ serverID: UUID, after error: SSHError) {
        lock.lock()
        let generation = (holds[serverID]?.generation ?? 0) + 1
        holds[serverID] = Hold(error: error, isActive: true, generation: generation)
        lock.unlock()
    }

    func release(_ serverID: UUID) {
        lock.lock()
        holds[serverID]?.isActive = false
        lock.unlock()
    }

    /// A saved credential change ends a rejected credential's hold (D40); a host-key hold stays.
    func releaseCredentialHold(_ serverID: UUID) {
        lock.lock()
        if case .authenticationFailed? = holds[serverID]?.error { holds[serverID]?.isActive = false }
        lock.unlock()
    }

    func isHeld(_ serverID: UUID) -> Bool {
        heldRefusal(for: serverID) != nil
    }

    /// What a call for the server gets while it is held; nil when it is not.
    func heldRefusal(for serverID: UUID) -> HostKeyHoldRefusal? {
        lock.lock()
        defer { lock.unlock() }
        guard let hold = holds[serverID], hold.isActive else { return nil }
        return HostKeyHoldRefusal(hostKeyError: hold.error)
    }

    /// The hold count a call starts under; refused while the server is held.
    private func admit(_ serverID: UUID) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let hold = holds[serverID] else { return 0 }
        if hold.isActive { throw HostKeyHoldRefusal(hostKeyError: hold.error) }
        return hold.generation
    }

    /// Refused when the server is held now or a hold was set since the call started.
    private func recheck(_ serverID: UUID, admittedAt generation: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let hold = holds[serverID], hold.isActive || hold.generation != generation else { return }
        throw HostKeyHoldRefusal(hostKeyError: hold.error)
    }

    /// Every call that can reach a host runs through here: refused for a held server; the transport runs
    /// the same check immediately before it opens a connection or sends a command; and an answer (result
    /// or error) that comes back after a hold was set is replaced by the refusal, so nothing flips to
    /// Connected and no late error counts as a new host-key failure (D35).
    func gated<T: Sendable>(_ server: HostConfig, _ call: () async throws -> T) async throws -> T {
        let serverID = server.id
        // Whatever a demo screen forgets to simulate ends here instead of dialling the made-up host.
        guard server.hostname != DemoServer.hostname else { throw SSHError.connectionFailed(DemoServer.refusal) }
        let generation = try admit(serverID)
        let check: @Sendable () throws -> Void = { [self] in
            try recheck(serverID, admittedAt: generation)
        }
        let rejected: @MainActor @Sendable (SSHError) -> Void = { [self] in onUserRejectedKey?(serverID, $0) }
        let result: T
        do {
            result = try await HostKeyHoldCheck.$current.withValue(check) {
                try await HostKeyHoldCheck.$userRejected.withValue(rejected) { try await call() }
            }
        } catch {
            try check()
            throw error
        }
        try check()
        return result
    }

    func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String? = nil) async throws
        -> String
    {
        try await gated(server) { try await base.execute(on: server, plan: plan, sudoPassword: sudoPassword) }
    }

    func execute(
        on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try await gated(server) {
            try await base.execute(on: server, command: command, timeout: timeout, channel: channel)
        }
    }

    func execute(
        on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try await gated(server) {
            try await base.execute(on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
        }
    }

    func execute(on server: HostConfig, rawCommand: String, input: String, timeout: TimeInterval = 10) async throws
        -> String
    {
        try await gated(server) {
            try await base.execute(on: server, rawCommand: rawCommand, input: input, timeout: timeout)
        }
    }

    func executeDirect(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10) async throws
        -> String
    {
        try await gated(server) { try await base.executeDirect(on: server, command: command, timeout: timeout) }
    }

    func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws
        -> String
    {
        try await gated(server) {
            try await base.executeDirect(on: server, rawCommand: rawCommand, timeout: timeout)
        }
    }

    func executeWithSudo(
        on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try await gated(server) {
            try await base.executeWithSudo(on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
        }
    }

    /// The Network tab's live stream (D42): refused for a held server like every other call.
    func executeStream(on server: HostConfig, command: String) async throws -> AsyncThrowingStream<String, Error> {
        try await gated(server) { try await base.executeStream(on: server, command: command) }
    }

    func primeSudoTicket(on server: HostConfig, password: String, channel: SSHClient.CommandChannel = .ops)
        async throws
    {
        try await gated(server) { try await base.primeSudoTicket(on: server, password: password, channel: channel) }
    }

    func prewarmChannels(for server: HostConfig) async {
        _ = try? await gated(server) { await base.prewarmChannels(for: server) }
    }

    /// What the transport measured on the last core poll; it contacts nothing.
    func roundTrip(for server: HostConfig) async -> TimeInterval? {
        await base.roundTrip(for: server)
    }

    /// Closing a connection and the local caches never contact the host.
    func disconnect(server: HostConfig) async {
        await base.disconnect(server: server)
    }

    func commandMetricsSnapshot() async -> [CommandMetricSample] {
        await base.commandMetricsSnapshot()
    }

    func cacheSudoPassword(for server: HostConfig, password: String) async {
        await base.cacheSudoPassword(for: server, password: password)
    }

    func getCachedSudoPassword(for server: HostConfig) async -> String? {
        await base.getCachedSudoPassword(for: server)
    }

    func sudoRejected(_ password: String, for server: HostConfig) async -> Bool {
        await base.sudoRejected(password, for: server)
    }
}
