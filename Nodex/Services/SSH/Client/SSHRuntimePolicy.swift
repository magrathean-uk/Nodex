import Foundation
import NodexCore

enum SSHRuntimePolicy {
    static func sudoWrapped(_ command: String) -> String {
        SSHRuntimePolicyLogic.sudoWrapped(command)
    }

    static func mayResend(_ command: String, readOnly: Bool, input: String? = nil) -> Bool {
        SSHRuntimePolicyLogic.mayResend(command, readOnly: readOnly, input: input)
    }

    static func shouldFallback(for error: Error, command: String, readOnly: Bool, input: String? = nil) -> Bool {
        guard let logicError = SSHRuntimeErrorLogic(error) else { return false }
        return SSHRuntimePolicyLogic.shouldFallback(for: logicError, command: command, readOnly: readOnly, input: input)
    }

    /// What a mutating or sudo command the shell lost ends with instead of being sent again (#7); nil when
    /// `error` is an outcome the command reported itself.
    static func outcomeUnknown(after error: Error) -> RemoteCommandOutcomeUnknown? {
        guard let logicError = SSHRuntimeErrorLogic(error),
            SSHRuntimePolicyLogic.outcomeIsUnknown(for: logicError)
        else { return nil }
        let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return RemoteCommandOutcomeUnknown(
            lostBecause: reason,
            connectionDropped: SSHRuntimePolicyLogic.shellClosedAfterSend(for: logicError)
        )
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
    /// The shell closed after the command was written (the connection dropped), rather than timing out or losing
    /// its status line: what a reboot or power-off that took effect looks like (D46).
    let connectionDropped: Bool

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

    static func sendTextCommand(sessionName: String, submit: Bool, clearingLine: Bool) -> String {
        TmuxWorkspacePolicyLogic.sendTextCommand(
            sessionName: sessionName, submit: submit, clearingLine: clearingLine)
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

    /// Primes the ticket with `password`. A session-cached password that sudo rejects as wrong is dropped before
    /// the error leaves, so the user is asked again rather than the stale one being retried.
    func prime(
        _ session: SudoSession, password: String, for serverID: SSHServerID, channel: SSHClient.CommandChannel
    ) async throws {
        do {
            try await session.prime(password: password, channel: channel)
        } catch let error as SSHError {
            if case .commandFailed(SSHRuntimePolicyLogic.sudoWrongPasswordMessage) = error,
                let cached = passwords[serverID], cached.utf8.elementsEqual(password.utf8)
            {
                passwords.removeValue(forKey: serverID)
            }
            throw error
        }
    }
}

struct SudoSession {
    let server: HostConfig
    let client: SSHClient

    /// Runs a privileged command (through sudo, or as the root login). It is never sent again on another channel
    /// when the shell loses it, whatever its plan says: its caller reports the outcome unknown (D46).
    func run(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport
    ) async throws -> String {
        if server.username.lowercased() == "root" {
            return try await runUser(rawCommand: rawCommand, timeout: timeout, transport: transport)
        }
        return try await runUser(
            rawCommand: SSHRuntimePolicy.sudoWrapped(rawCommand),
            timeout: timeout,
            transport: transport
        )
    }

    func prime(password: String, channel: SSHClient.CommandChannel, timeout: TimeInterval = 10) async throws {
        if server.username.lowercased() == "root" { return }
        // No terminal input: sudo could otherwise read the shell lines typed behind it.
        let check = try await client.executeWithStatus(
            on: server,
            rawCommand: "sudo -n true </dev/null",
            timeout: 5,
            channel: channel,
            readOnly: true
        )
        if check.exitCode == 0 { return }
        // A missing sudo is not helped by a password. Any other probe failure (a command allowlist can refuse
        // `true` yet permit `sudo -v`) goes on to the password step: only its result is classified.
        if SSHRuntimePolicyLogic.classifySudoFailure(exitCode: check.exitCode, output: check.output, timedOut: false)
            == .unavailable
        {
            throw SSHError.commandFailed(SSHRuntimePolicyLogic.sudoUnavailableMessage)
        }
        let result = try await client.executeWithStatus(
            on: server,
            rawCommand: SSHRuntimePolicyLogic.sudoPrimeCommand,
            timeout: timeout,
            channel: channel,
            input: password
        )
        // The caller caches the password only when this returns, so a rejected one is never kept.
        // Classified on the unstripped text: stripping a short password would cut sudo's own words. Only the
        // stripped text is ever shown.
        let failure = SSHRuntimePolicyLogic.classifySudoFailure(
            exitCode: result.exitCode, output: result.unstrippedOutput ?? result.output, timedOut: false)
        switch failure {
        case nil: return
        case .wrongPassword?: throw SSHError.commandFailed(SSHRuntimePolicyLogic.sudoWrongPasswordMessage)
        case .notInSudoers?: throw SSHError.commandFailed(SSHRuntimePolicyLogic.sudoNotInSudoersMessage)
        case .unavailable?: throw SSHError.commandFailed(SSHRuntimePolicyLogic.sudoUnavailableMessage)
        case .other?: throw SSHError.commandFailed("sudo -v failed: \(result.output)")
        }
    }

    private func runUser(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport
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
                readOnly: false
            )
        }
    }
}

extension SSHClient {
    func sudoSession(for server: HostConfig) -> SudoSession {
        SudoSession(server: server, client: self)
    }

    /// Runs a command that reads one line of terminal input, for text that must not be an argument of a process on
    /// the server. It is never sent again: a lost result ends with RemoteCommandOutcomeUnknown.
    func execute(
        on server: HostConfig,
        rawCommand: String,
        input: String,
        timeout: TimeInterval = 10
    ) async throws -> String {
        do {
            let result = try await executeWithStatus(
                on: server, rawCommand: rawCommand, timeout: timeout, input: input)
            guard result.exitCode == 0 else {
                throw SSHError.commandFailed("Exit \(result.exitCode): \(result.output)")
            }
            return result.output
        } catch {
            if let unknown = SSHRuntimePolicy.outcomeUnknown(after: error) {
                throw unknown
            }
            throw error
        }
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
