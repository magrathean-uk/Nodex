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

    /// Whether the command got no answer in time. The text decides only for a lost connection and for an error from
    /// outside the app: a command that failed carries its own output, which can say "timed out" about anything.
    static func isTimeout(_ error: Error) -> Bool {
        switch error {
        case SSHError.timeout: return true
        case SSHError.connectionFailed(let reason): return saysTimedOut(reason)
        case is SSHError, is SudoRefusal: return false
        default: return saysTimedOut(error.localizedDescription)
        }
    }

    private static func saysTimedOut(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains("timed out")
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

/// sudo did not grant a ticket, so the command that needed it was never sent.
struct SudoRefusal: LocalizedError, Sendable {
    let failure: SudoPrimeFailure
    /// What sudo said, for a failure without a text of its own. It never holds the password.
    var output = ""

    var errorDescription: String? {
        switch failure {
        case .wrongPassword: return SSHRuntimePolicyLogic.sudoWrongPasswordMessage
        case .notInSudoers: return SSHRuntimePolicyLogic.sudoNotInSudoersMessage
        case .unavailable: return SSHRuntimePolicyLogic.sudoUnavailableMessage
        case .other: return "sudo -v failed: \(output)"
        }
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
    private var memory = SudoPasswordMemory<SSHServerID>()
    /// The servers that are being sent a password now, with the callers whose turn comes after it.
    private var turns: [SSHServerID: [CheckedContinuation<Void, Never>]] = [:]
    /// How many commands rely on a sudo ticket of the server now, and who waits until none does.
    private var ticketUsers: [SSHServerID: Int] = [:]
    private var waitingForNoUser: [SSHServerID: [CheckedContinuation<Void, Never>]] = [:]

    func cachedPassword(for serverID: SSHServerID) -> String? {
        memory.acceptedPassword(for: serverID)
    }

    func wasRejected(_ password: String, for serverID: SSHServerID) -> Bool {
        memory.wasRejected(password, for: serverID)
    }

    func connectionEnded(for serverID: SSHServerID) {
        memory.connectionEnded(for: serverID)
    }

    func credentialsChanged(for serverID: SSHServerID) {
        memory.credentialsChanged(for: serverID)
    }

    /// Primes the ticket with `password` and keeps it for the connection once sudo has accepted it, never when no
    /// password was needed: it could be wrong. One that sudo has rejected is not sent again, unless the user has just
    /// `typed` it. The password steps of a server run one after another, so that callers that start together with the
    /// same wrong password cost one failed attempt and not one each.
    func prime(
        _ session: SudoSession, password: String, typed: Bool = false, for serverID: SSHServerID,
        channel: SSHClient.CommandChannel, timeout: TimeInterval = 10
    ) async throws {
        while true {
            let start = memory.moment(of: serverID)
            try refuseRejected(password, typed: typed, for: serverID)
            // Not part of the turn: this can wait for minutes behind an action on the same shell.
            guard try await session.needsPassword(channel: channel) else { return }

            await takeTurn(for: serverID)
            defer { endTurn(for: serverID) }
            try Task.checkCancellation()
            try refuseRejected(password, typed: typed, for: serverID)
            let now = memory.moment(of: serverID)
            // The user may have disconnected meanwhile: sending would open a new connection.
            guard now.connection == start.connection else {
                throw SSHError.connectionFailed(SSHRuntimePolicyLogic.notSentMessage)
            }
            // This terminal may be unlocked by now, and sudo takes any password then without a look at it.
            guard now.unlocks == start.unlocks else { continue }

            do {
                try await session.unlock(password: password, channel: channel, timeout: timeout)
                memory.accept(password, for: serverID, since: start)
                return
            } catch let refusal as SudoRefusal {
                if refusal.failure == .wrongPassword { memory.reject(password, for: serverID) }
                throw refusal
            }
        }
    }

    private func refuseRejected(_ password: String, typed: Bool, for serverID: SSHServerID) throws {
        guard memory.maySend(password, typed: typed, to: serverID) else { throw SudoRefusal(failure: .wrongPassword) }
    }

    private func takeTurn(for serverID: SSHServerID) async {
        guard turns[serverID] != nil else {
            turns[serverID] = []
            return
        }
        await withCheckedContinuation { turns[serverID, default: []].append($0) }
    }

    private func endTurn(for serverID: SSHServerID) {
        guard var waiting = turns[serverID], !waiting.isEmpty else {
            turns[serverID] = nil
            return
        }
        let next = waiting.removeFirst()
        turns[serverID] = waiting
        next.resume()
    }

    // MARK: - Tickets in use

    /// From before a command's password step until its result: its ticket must not go in between. One count for all
    /// shells, because a server can be set to share a ticket between them.
    func beginTicketUse(on serverID: SSHServerID) {
        ticketUsers[serverID, default: 0] += 1
    }

    func endTicketUse(on serverID: SSHServerID) {
        let left = (ticketUsers[serverID] ?? 1) - 1
        ticketUsers[serverID] = left > 0 ? left : nil
        guard left <= 0 else { return }
        for waiting in waitingForNoUser.removeValue(forKey: serverID) ?? [] { waiting.resume() }
    }

    func waitUntilTicketsAreUnused(on serverID: SSHServerID) async {
        guard ticketUsers[serverID] != nil else { return }
        await withCheckedContinuation { waitingForNoUser[serverID, default: []].append($0) }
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
        if SudoPasswordPolicy.isRootLogin(server.username) {
            return try await runUser(rawCommand: rawCommand, timeout: timeout, transport: transport)
        }
        return try await runUser(
            rawCommand: SSHRuntimePolicy.sudoWrapped(rawCommand),
            timeout: timeout,
            transport: transport
        )
    }

    /// False when sudo asks for none: a root login, a live ticket or passwordless sudo.
    func needsPassword(channel: SSHClient.CommandChannel) async throws -> Bool {
        if SudoPasswordPolicy.isRootLogin(server.username) { return false }
        // No terminal input: sudo could otherwise read the shell lines typed behind it.
        let check = try await client.executeWithStatus(
            on: server,
            rawCommand: "sudo -n true </dev/null",
            timeout: 5,
            channel: channel,
            readOnly: true
        )
        if check.exitCode == 0 { return false }
        // A missing sudo is not helped by a password. Any other probe failure (a command allowlist can refuse
        // `true` yet permit `sudo -v`) goes on to the password step: only its result is classified.
        if SSHRuntimePolicyLogic.classifySudoFailure(exitCode: check.exitCode, output: check.output, timedOut: false)
            == .unavailable
        {
            throw SudoRefusal(failure: .unavailable)
        }
        return true
    }

    /// Sends the password. It returns when sudo took it. SudoSessionCache.prime is its only caller: a live ticket
    /// would make sudo take any password.
    func unlock(password: String, channel: SSHClient.CommandChannel, timeout: TimeInterval) async throws {
        let result = try await client.executeWithStatus(
            on: server,
            rawCommand: SSHRuntimePolicyLogic.sudoPrimeCommand,
            timeout: timeout,
            channel: channel,
            input: password
        )
        // Classified on the unstripped text: stripping a short password would cut sudo's own words. Only the
        // stripped text is ever shown.
        let failure = SSHRuntimePolicyLogic.classifySudoFailure(
            exitCode: result.exitCode, output: result.unstrippedOutput ?? result.output, timedOut: false)
        if let failure { throw SudoRefusal(failure: failure, output: result.output) }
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
