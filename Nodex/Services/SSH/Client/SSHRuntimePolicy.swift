import Foundation
import NodexCore

enum SSHRuntimePolicy {
    static func sudoWrapped(_ command: String) -> String {
        SSHRuntimePolicyLogic.sudoWrapped(command)
    }

    static func shouldFallback(for error: Error, readOnly: Bool) -> Bool {
        guard let logicError = SSHRuntimeErrorLogic(error) else { return false }
        return SSHRuntimePolicyLogic.shouldFallback(for: logicError, readOnly: readOnly)
    }

    /// What a mutating or sudo command the shell lost ends with instead of being sent again (#7); nil when
    /// `error` is an outcome the command reported itself.
    static func outcomeUnknown(after error: Error) -> RemoteCommandOutcomeUnknown? {
        guard let logicError = SSHRuntimeErrorLogic(error),
            SSHRuntimePolicyLogic.outcomeIsUnknown(for: logicError)
        else { return nil }
        let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return RemoteCommandOutcomeUnknown(lostBecause: reason)
    }

    static func shouldResetRunner(for error: Error) -> Bool {
        guard let logicError = SSHRuntimeErrorLogic(error) else { return false }
        return SSHRuntimePolicyLogic.shouldResetRunner(for: logicError)
    }
}

private extension SSHRuntimeErrorLogic {
    init?(_ error: Error) {
        guard let sshError = error as? SSHError else { return nil }
        switch sshError {
        case .connectionFailed(let message):
            self = .connectionFailed(message)
        case .commandFailed(let message):
            self = .commandFailed(message)
        case .authenticationFailed:
            self = .authenticationFailed
        case .timeout:
            self = .timeout
        case .parseError:
            self = .parseError
        default:
            return nil
        }
    }
}

/// A mutating or sudo command whose result the shell runner lost (it timed out, its session closed, or its exit
/// status was unreadable). It may have run, so it is not sent again; the user checks the server first (#7).
struct RemoteCommandOutcomeUnknown: LocalizedError, Sendable {
    let lostBecause: String

    var errorDescription: String? {
        "Outcome unknown: the command may have run, but its result was lost (\(lostBecause)). "
            + "Nodex did not send it again; check the server before you retry."
    }
}

enum TmuxWorkspacePolicy {
    static func defaultSessionName(for serverID: UUID) -> String {
        TmuxWorkspacePolicyLogic.defaultSessionName(for: serverID)
    }

    static func sanitizedSessionName(_ raw: String, fallbackID: UUID) -> String {
        TmuxWorkspacePolicyLogic.sanitizedSessionName(raw, fallbackID: fallbackID)
    }

    static func shellQuoted(_ raw: String) -> String {
        TmuxWorkspacePolicyLogic.shellQuoted(raw)
    }

    static func ensureCommand(sessionName: String) -> String {
        TmuxWorkspacePolicyLogic.ensureCommand(sessionName: sessionName)
    }

    static func captureCommand(sessionName: String, lines: Int) -> String {
        TmuxWorkspacePolicyLogic.captureCommand(sessionName: sessionName, lines: lines)
    }

    static func sendLiteralCommand(sessionName: String, text: String) -> String {
        TmuxWorkspacePolicyLogic.sendLiteralCommand(sessionName: sessionName, text: text)
    }

    static func sendEnterCommand(sessionName: String) -> String {
        TmuxWorkspacePolicyLogic.sendEnterCommand(sessionName: sessionName)
    }

    static func interruptCommand(sessionName: String) -> String {
        TmuxWorkspacePolicyLogic.interruptCommand(sessionName: sessionName)
    }

    static func killCommand(sessionName: String) -> String {
        TmuxWorkspacePolicyLogic.killCommand(sessionName: sessionName)
    }
}

actor SudoSessionCache {
    private var passwords: [SSHServerID: String] = [:]

    func cachePassword(_ password: String, for serverID: SSHServerID) {
        passwords[serverID] = password
    }

    func cachedPassword(for serverID: SSHServerID) -> String? {
        passwords[serverID]
    }

    func clear(for serverID: SSHServerID) {
        passwords.removeValue(forKey: serverID)
    }
}

struct SudoSession {
    let server: HostConfig
    let client: SSHClient

    func run(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport,
        readOnly: Bool = false
    ) async throws -> String {
        if server.username.lowercased() == "root" {
            return try await runUser(rawCommand: rawCommand, timeout: timeout, transport: transport, readOnly: readOnly)
        }
        return try await runUser(
            rawCommand: SSHRuntimePolicy.sudoWrapped(rawCommand),
            timeout: timeout,
            transport: transport,
            readOnly: readOnly
        )
    }

    func prime(password: String, channel: SSHClient.CommandChannel) async throws {
        if server.username.lowercased() == "root" { return }
        let check = try await client.executeWithStatus(
            on: server,
            rawCommand: "sudo -n true",
            timeout: 5,
            channel: channel,
            readOnly: true
        )
        if check.exitCode == 0 { return }
        let lower = check.output.lowercased()
        if lower.contains("command not found") || lower.contains("sudo: not found") {
            throw SSHError.commandFailed("sudo is not available on this host.")
        }
        let result = try await client.executeWithStatus(
            on: server,
            rawCommand: "sudo -S -p '' -v",
            timeout: 10,
            channel: channel,
            input: password
        )
        guard result.exitCode == 0 else {
            throw SSHError.commandFailed("sudo -v failed: \(result.output)")
        }
    }

    private func runUser(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport,
        readOnly: Bool
    ) async throws -> String {
        switch transport {
        case .direct:
            return try await client.executeDirect(on: server, rawCommand: rawCommand, timeout: timeout)
        case .shell(let channel):
            return try await client.execute(
                on: server,
                rawCommand: rawCommand,
                timeout: timeout,
                channel: SSHClient.CommandChannel(channel),
                readOnly: readOnly
            )
        }
    }
}

extension SSHClient {
    func sudoSession(for server: HostConfig) -> SudoSession {
        SudoSession(server: server, client: self)
    }
}

extension RemoteCommandPlan {
    var sudoChannel: SSHClient.CommandChannel {
        switch transport {
        case .direct: return .ops
        case .shell(let channel): return SSHClient.CommandChannel(channel)
        }
    }
}
