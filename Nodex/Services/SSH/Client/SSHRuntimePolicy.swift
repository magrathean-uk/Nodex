import Foundation

enum SSHRuntimePolicy {
    static func sudoWrapped(_ command: String) -> String {
        let escaped = command.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "sudo -n sh -c '\(escaped)'"
    }

    static func shouldFallback(for error: Error) -> Bool {
        guard let sshError = error as? SSHError else { return false }
        switch sshError {
        case .connectionFailed(let message):
            return message.localizedCaseInsensitiveContains("shell session closed")
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1")
                || lower.contains("__nodex")
                || lower.contains("printf")
        case .authenticationFailed:
            return false
        case .timeout:
            return true
        default:
            return false
        }
    }

    static func shouldResetRunner(for error: Error) -> Bool {
        guard let sshError = error as? SSHError else { return false }
        switch sshError {
        case .timeout, .connectionFailed:
            return true
        case .commandFailed(let message):
            let lower = message.lowercased()
            return lower.contains("exit -1")
                || lower.contains("__nodex")
                || lower.contains("shell session closed")
        default:
            return false
        }
    }
}
