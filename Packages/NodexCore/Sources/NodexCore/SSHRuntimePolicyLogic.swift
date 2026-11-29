import Foundation

public enum SSHRuntimeErrorLogic: Equatable, Sendable {
    case connectionFailed(String)
    case commandFailed(String)
    case authenticationFailed
    case timeout
    case parseError
}

public enum SSHRuntimePolicyLogic {
    public static func sudoWrapped(_ command: String) -> String {
        let escaped = command.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "sudo -n sh -c '\(escaped)'"
    }

    /// What the shell runner reports for a command still in its queue, never written, when the shell closed (D46).
    public static let notSentMessage = "Not sent: the shell session closed before Nodex wrote this command; nothing ran."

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
        case .connectionFailed:
            return shellClosedAfterSend(for: error)
        case .commandFailed(let message):
            return message.lowercased().hasPrefix("exit -1:")
        case .timeout:
            return true
        case .authenticationFailed, .parseError:
            return false
        }
    }

    /// A lost or unsent command is sent again on a direct exec channel only when it is read-only. A mutating or
    /// sudo command is never re-sent automatically: its caller reports that the outcome is unknown, or that it
    /// was not sent (#7, D46).
    public static func shouldFallback(for error: SSHRuntimeErrorLogic, readOnly: Bool) -> Bool {
        readOnly && (outcomeIsUnknown(for: error) || wasNotSent(for: error))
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
