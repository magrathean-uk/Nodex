import Foundation
import NodexCore

enum SSHError: Error, LocalizedError, Sendable {
    case notImplemented
    case connectionFailed(String)
    case commandFailed(String)
    case authenticationFailed(String)
    case parseError(String)
    case timeout
    case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
    case hostKeyNotTrusted(host: String)
    /// The saved host keys could not be read or written, so nothing was sent. The text is for the user.
    case hostKeyStoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .notImplemented:
            return "SSH is not yet implemented."
        case .connectionFailed(let message):
            return "SSH connection failed: \(message)"
        case .commandFailed(let message):
            return "SSH command failed: \(message)"
        case .authenticationFailed(let message):
            return "Authentication failed: \(message)"
        case .parseError(let message):
            return "Failed to parse response: \(message)"
        case .timeout:
            return "SSH command timed out."
        case .hostKeyMismatch(let host, _, _):
            return "Host key mismatch for \(host)."
        case .hostKeyNotTrusted(let host):
            return "Host key not trusted for \(host)."
        case .hostKeyStoreFailed(let message):
            return message
        }
    }
}

protocol RemoteCommandExecutor: Sendable {
    func execute(
        on server: HostConfig,
        plan: RemoteCommandPlan,
        sudoPassword: String?
    ) async throws -> String

    func execute(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String

    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String

    func executeDirect(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval
    ) async throws -> String

    func executeWithSudo(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval,
        channel: SSHClient.CommandChannel
    ) async throws -> String
}

extension SSHClient: RemoteCommandExecutor {}

extension RemoteCommandExecutor {
    func execute(
        on server: HostConfig,
        plan: RemoteCommandPlan
    ) async throws -> String {
        try await execute(on: server, plan: plan, sudoPassword: nil)
    }
}

extension SSHClient.CommandChannel {
    init(_ channel: RemoteCommandChannel) {
        switch channel {
        case .fast:
            self = .fast
        case .ops:
            self = .ops
        case .logs:
            self = .logs
        }
    }
}

extension RemoteCommandChannel {
    init(_ channel: SSHClient.CommandChannel) {
        switch channel {
        case .fast:
            self = .fast
        case .ops:
            self = .ops
        case .logs:
            self = .logs
        }
    }
}
