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

    /// The shell runner lost a command it had sent: it timed out, its shell session closed under it, or its
    /// status line came back unreadable ("Exit -1:", which only the runner writes; a shell exit status is never
    /// negative). Whether the command ran is unknown. Only the runner's own errors count, never the text of a
    /// command's output (#7).
    public static func outcomeIsUnknown(for error: SSHRuntimeErrorLogic) -> Bool {
        switch error {
        case .connectionFailed(let message):
            return message.localizedCaseInsensitiveContains("shell session closed")
        case .commandFailed(let message):
            return message.lowercased().hasPrefix("exit -1:")
        case .timeout:
            return true
        case .authenticationFailed, .parseError:
            return false
        }
    }

    /// A lost command is sent again on a direct exec channel only when it is read-only. A mutating or sudo
    /// command is never re-sent automatically: its caller reports that the outcome is unknown (#7).
    public static func shouldFallback(for error: SSHRuntimeErrorLogic, readOnly: Bool) -> Bool {
        readOnly && outcomeIsUnknown(for: error)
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
