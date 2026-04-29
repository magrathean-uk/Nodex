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

    public static func shouldFallback(for error: SSHRuntimeErrorLogic) -> Bool {
        switch error {
        case .connectionFailed(let message):
            return message.localizedCaseInsensitiveContains("shell session closed")
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1")
                || lower.contains("__nodex")
                || lower.contains("printf")
        case .timeout:
            return true
        case .authenticationFailed, .parseError:
            return false
        }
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
