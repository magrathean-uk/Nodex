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

/// The view model's one path to a server (D34). AppViewModel.sshClient is this client and
/// MonitoringService runs on it, so every fetch, refresh, feature poll, heartbeat, probe and action
/// reaches the host through here. A server whose host key was rejected or changed is held: every call
/// for it throws that host-key error without opening a connection, so no screen, poll or later step
/// of a refresh can raise another trust prompt or mismatch alert (#8). Only connect() releases a hold
/// (the user's Connect or Retry), just before its own attempt, whose handshake is the trust flow.
final class HostKeyGatedSSHClient: RemoteCommandExecutor, @unchecked Sendable {
    let base: SSHClient
    private let lock = NSLock()
    private var holds: [UUID: SSHError] = [:]

    init(base: SSHClient) {
        self.base = base
    }

    /// Holds the server whose request met `error` (a rejected or changed key).
    func hold(_ serverID: UUID, after error: SSHError) {
        lock.lock()
        holds[serverID] = error
        lock.unlock()
    }

    func release(_ serverID: UUID) {
        lock.lock()
        holds[serverID] = nil
        lock.unlock()
    }

    func isHeld(_ serverID: UUID) -> Bool {
        heldError(for: serverID) != nil
    }

    private func heldError(for serverID: UUID) -> SSHError? {
        lock.lock()
        defer { lock.unlock() }
        return holds[serverID]
    }

    private func admit(_ server: HostConfig) throws {
        if let error = heldError(for: server.id) { throw error }
    }

    func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String? = nil) async throws
        -> String
    {
        try admit(server)
        return try await base.execute(on: server, plan: plan, sudoPassword: sudoPassword)
    }

    func execute(
        on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try admit(server)
        return try await base.execute(on: server, command: command, timeout: timeout, channel: channel)
    }

    func execute(
        on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try admit(server)
        return try await base.execute(on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
    }

    func executeDirect(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10) async throws
        -> String
    {
        try admit(server)
        return try await base.executeDirect(on: server, command: command, timeout: timeout)
    }

    func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws
        -> String
    {
        try admit(server)
        return try await base.executeDirect(on: server, rawCommand: rawCommand, timeout: timeout)
    }

    func executeWithSudo(
        on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10,
        channel: SSHClient.CommandChannel = .ops
    ) async throws -> String {
        try admit(server)
        return try await base.executeWithSudo(on: server, rawCommand: rawCommand, timeout: timeout, channel: channel)
    }

    func primeSudoTicket(on server: HostConfig, password: String, channel: SSHClient.CommandChannel = .ops)
        async throws
    {
        try admit(server)
        try await base.primeSudoTicket(on: server, password: password, channel: channel)
    }

    func prewarmChannels(for server: HostConfig) async {
        guard !isHeld(server.id) else { return }
        await base.prewarmChannels(for: server)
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
}
