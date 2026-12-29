import Foundation

public enum SSHRuntimeErrorLogic: Equatable, Sendable {
    case connectionFailed(String)
    case commandFailed(String)
    case authenticationFailed
    case timeout
    case parseError
}

/// Why `sudo -v` did not grant a ticket (issue #26 item 4).
public enum SudoPrimeFailure: Equatable, Sendable {
    case wrongPassword
    case notInSudoers
    case unavailable
    case other
}

public enum SSHRuntimePolicyLogic {
    public static let sudoWrongPasswordMessage = "Wrong sudo password."
    public static let sudoNotInSudoersMessage = "This account is not allowed to use sudo on this host (not in the sudoers file)."
    public static let sudoUnavailableMessage = "sudo is not available on this host."

    /// Primes the sudo ticket from one line of PTY input. `head -n 1` reads that line and exits, so sudo sees one
    /// line then end of input (the group's `|| :` keeps sudo's own status under pipefail when sudo exits before head
    /// writes and head dies of SIGPIPE): a wrong password makes its next read fail at once instead of waiting on the open
    /// PTY for a retry. The password is never an argument of any process and no shell variable holds it. Terminal
    /// echo is off while the line is read (the tty settings are saved, then restored on every path; both best
    /// effort), and PTYCommandRunner strips the input from the output whatever the tty did. LC_ALL=C keeps sudo's
    /// messages matchable.
    public static let sudoPrimeCommand =
        "_nodex_st=$(stty -g 2>/dev/null); stty -echo 2>/dev/null; { head -n 1 || :; } | LC_ALL=C sudo -S -p '' -v; "
        + "_nodex_rc=$?; stty \"$_nodex_st\" 2>/dev/null; (exit $_nodex_rc)"

    /// Maps a sudo run's status and output to why it failed; nil when it succeeded. A timed-out run is only
    /// classified by what it already printed. Not being in sudoers is checked before the wrong-password words:
    /// sudo only says it after a correct password.
    public static func classifySudoFailure(exitCode: Int, output: String, timedOut: Bool) -> SudoPrimeFailure? {
        if !timedOut && exitCode == 0 { return nil }
        let text = output.lowercased()
        if text.contains("is not in the sudoers file") || text.contains("is not allowed to execute")
            || text.contains("may not run sudo") || text.contains("is not allowed to run sudo")
        {
            return .notInSudoers
        }
        if text.contains("sorry, try again") || text.contains("incorrect password")
            || text.contains("no password was provided")
        {
            return .wrongPassword
        }
        if timedOut { return .other }
        if exitCode == 127 || text.contains("command not found") || text.contains("sudo: not found") {
            return .unavailable
        }
        return .other
    }

    public static func sudoWrapped(_ command: String) -> String {
        "sudo -n sh -c \(ShellArgument.quoteScalars(command))"
    }

    /// What the shell runner reports for a command still in its queue, never written, when the shell closed (D46).
    public static let notSentMessage = "Not sent: the shell session closed before Nodex wrote this command; nothing ran."

    /// What the runner reports for the command in flight when the connection closed before its write was
    /// confirmed: it may or may not have reached the server (D48).
    public static let writeUnconfirmedMessage = "Connection closed before the command's write was confirmed"

    /// What the runner reports for the command in flight when Nodex itself closed the shell (a disconnect or a
    /// runner reset) while it awaited its result: not a dropped connection (D48).
    public static let localResetMessage = "Shell reset by Nodex while the command awaited its result"

    /// The command never reached the shell (see notSentMessage): nothing ran.
    public static func wasNotSent(for error: SSHRuntimeErrorLogic) -> Bool {
        guard case .connectionFailed(let message) = error else { return false }
        return message.hasPrefix("Not sent:")
    }

    /// The shell closed under a command it had written: the connection dropped, as when a reboot takes effect (D46).
    public static func shellClosedAfterSend(for error: SSHRuntimeErrorLogic) -> Bool {
        guard case .connectionFailed(let message) = error, !wasNotSent(for: error) else { return false }
        return message.localizedCaseInsensitiveContains("shell session closed")
    }

    /// The shell runner lost a command it had sent: it timed out, its shell session closed under it, or its
    /// status line came back unreadable ("Exit -1:", which only the runner writes; a shell exit status is never
    /// negative). Whether the command ran is unknown. Only the runner's own errors count, never the text of a
    /// command's output (#7).
    public static func outcomeIsUnknown(for error: SSHRuntimeErrorLogic) -> Bool {
        switch error {
        case .connectionFailed(let message):
            return shellClosedAfterSend(for: error) || message == writeUnconfirmedMessage
                || message == localResetMessage
        case .commandFailed(let message):
            return message.lowercased().hasPrefix("exit -1:")
        case .timeout:
            return true
        case .authenticationFailed, .parseError:
            return false
        }
    }

    /// Whether a command got no answer in time. Its text decides only for a lost connection: a command that failed
    /// carries its own output, which can say "timed out" about anything.
    public static func isTimeout(_ error: SSHRuntimeErrorLogic) -> Bool {
        switch error {
        case .timeout: return true
        case .connectionFailed(let reason): return saysTimedOut(reason)
        case .commandFailed, .authenticationFailed, .parseError: return false
        }
    }

    public static func saysTimedOut(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains("timed out")
    }

    /// The command runs sudo (a sudo plan's wrapper, an inline `sudo -n sh -c`, the ticket probe `sudo -n true`):
    /// the word sudo appears in its text. Matching the word anywhere errs towards never sending it twice (D48).
    public static func runsSudo(_ command: String) -> Bool {
        command.range(of: #"\bsudo\b"#, options: .regularExpression) != nil
    }

    /// Whether a command may ever be sent a second time, on a direct exec channel: only a read-only command that
    /// takes no input and does not run sudo, whatever its caller's read-only flag says (#7, D46, D48).
    public static func mayResend(_ command: String, readOnly: Bool, input: String? = nil) -> Bool {
        readOnly && (input ?? "").isEmpty && !runsSudo(command)
    }

    /// A lost or unsent command is sent again on a direct exec channel only when it may be re-sent (mayResend).
    /// A mutating or sudo command is never re-sent automatically: its caller reports that the outcome is unknown,
    /// or that it was not sent (#7, D46, D48).
    public static func shouldFallback(
        for error: SSHRuntimeErrorLogic, command: String, readOnly: Bool, input: String? = nil
    ) -> Bool {
        mayResend(command, readOnly: readOnly, input: input) && (outcomeIsUnknown(for: error) || wasNotSent(for: error))
    }

    public static func shouldResetRunner(for error: SSHRuntimeErrorLogic) -> Bool {
        switch error {
        case .timeout, .connectionFailed:
            return true
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1")
                || lower.contains("__nodex")
                || lower.contains("shell session closed")
        case .authenticationFailed, .parseError:
            return false
        }
    }
}
