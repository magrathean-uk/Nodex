import Foundation
import NodexCore
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

// The onboarding authentication test's unpooled path (moved out of RealSSHExecutor.swift unchanged).
extension SSHClient {
    /// One command on a private connection that is never pooled: the onboarding authentication test must
    /// prove its own draft credential, so no saved-server poll can join or reuse it and its rejection
    /// reaches only this caller. It makes the checks and host-key contacts of resolveConnection, keeps
    /// no entry in `connections` or `authTrackers`, and closes the connection on every path. Only a
    /// transport error is tried again (never a rejected credential or a host-key error).
    /// A caller that may stop waiting passes its own `authTracker`, which then still says how far the sign-in got.
    func executeOnPrivateConnection(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10,
        maxRetries: Int = 1,
        authTracker: AuthAttemptTracker? = nil
    ) async throws -> String {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await runOnPrivateConnection(
                    on: server, rawCommand: rawCommand, timeout: timeout, authTracker: authTracker)
            } catch let error as SSHError {
                switch error {
                case .authenticationFailed, .parseError, .hostKeyMismatch, .hostKeyNotTrusted, .hostKeyStoreFailed:
                    throw error
                default:
                    if attempt >= maxRetries { throw error }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt >= maxRetries { throw error }
            }
            attempt += 1
        }
    }

    func runOnPrivateConnection(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        authTracker: AuthAttemptTracker?
    ) async throws -> String {
        guard await MainActor.run(body: { KnownHostsStore.shared.isAvailable }) else {
            throw SSHError.connectionFailed(KnownHostsStoreError.notConfigured.localizedDescription)
        }
        try HostKeyHoldCheck.verify()
        let connection = SSHActiveConnection(
            hostConfig: server,
            authTracker: authTracker ?? SSHAuthenticationCoordinator.makeTracker(for: server),
            group: sharedEventLoopGroup
        )
        defer { Task { await connection.close() } }
        let task = Task<Channel, Error> {
            try HostKeyHoldCheck.verify()
            return try await performConnect(
                to: server, group: connection.group, authTracker: connection.authTracker)
        }
        connection.connectionTask = task
        connection.channel = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        connection.connectionTask = nil
        try HostKeyHoldCheck.verify()
        return try await runDirectCommand(rawCommand, using: connection, timeout: timeout)
    }
}
