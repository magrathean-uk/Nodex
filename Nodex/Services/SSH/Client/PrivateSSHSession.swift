import Foundation
import NIOCore
import NIOPosix
import NodexCore

/// One signed-in connection outside the shared pool, for the checks and the first readings of a server that is
/// not saved yet. A pooled connection would stay open after the user decides against the server, with no screen
/// that shows or closes it, and closing it could end the session of a saved server on the same address.
/// Every command runs directly on this connection, whatever transport its plan names. Whoever opens it closes it.
struct PrivateSSHSession: RemoteCommandExecutor {
    private let connection: SSHActiveConnection
    private let channel: Channel

    fileprivate init(connection: SSHActiveConnection, channel: Channel) {
        self.connection = connection
        self.channel = channel
    }

    /// Also ends a command that is still running. Safe to call more than once.
    func close() {
        channel.close(promise: nil)
    }

    private func run(_ rawCommand: String, timeout: TimeInterval) async throws -> String {
        try Task.checkCancellation()
        try HostKeyHoldCheck.verify()
        return try await withTaskCancellationHandler {
            try await SSHClient.shared.runDirectCommand(rawCommand, using: connection, timeout: timeout)
        } onCancel: {
            close()
        }
    }

    func execute(
        on server: HostConfig,
        plan: RemoteCommandPlan,
        sudoPassword: String?
    ) async throws -> String {
        guard plan.privilege == .user else { throw Self.sudoUnavailable }
        return try await run(plan.rawCommand, timeout: plan.timeout)
    }

    func execute(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String {
        try await run(command.raw, timeout: timeout)
    }

    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String {
        try await run(rawCommand, timeout: timeout)
    }

    func executeDirect(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval
    ) async throws -> String {
        try await run(command.raw, timeout: timeout)
    }

    func executeWithSudo(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String {
        throw Self.sudoUnavailable
    }

    private static let sudoUnavailable = SSHError.commandFailed("A connection test runs no sudo command.")
}

extension SSHClient {
    /// Signs in with `server`'s own credential, with the same trust-store, hold and host-key checks as
    /// `executeOnPrivateConnection`, and hands the open connection to the caller.
    func openPrivateSession(on server: HostConfig) async throws -> PrivateSSHSession {
        guard await MainActor.run(body: { KnownHostsStore.shared.isAvailable }) else {
            throw SSHError.connectionFailed(KnownHostsStoreError.notConfigured.localizedDescription)
        }
        try HostKeyHoldCheck.verify()
        let connection = SSHActiveConnection(
            hostConfig: server,
            authTracker: SSHAuthenticationCoordinator.makeTracker(for: server),
            group: sharedEventLoopGroup
        )
        let task = Task<Channel, Error> {
            try HostKeyHoldCheck.verify()
            return try await performConnect(
                to: server, group: connection.group, authTracker: connection.authTracker)
        }
        let channel = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        // Cancelled as the sign-in completed: nobody would close it.
        guard !Task.isCancelled else {
            channel.close(promise: nil)
            throw CancellationError()
        }
        connection.channel = channel
        return PrivateSSHSession(connection: connection, channel: channel)
    }
}
