import Foundation

enum SSHConnectionErrorMapper {
    static func map(
        _ error: Error,
        server: HostConfig,
        authTracker: AuthAttemptTracker?
    ) -> SSHError {
        // Host-key decisions, and a trust store that cannot be used, must reach callers unchanged:
        // reconnect and the mismatch/untrusted UI only stop on these cases.
        if let sshError = error as? SSHError {
            switch sshError {
            case .hostKeyMismatch, .hostKeyNotTrusted, .hostKeyStoreFailed:
                return sshError
            case .timeout:
                authTracker?.signInTimedOut()
            default:
                break
            }
        }

        // The message never carries the diagnostic log: callers pick their wording from it, and the log names
        // the sign-in method. Screens that show the log read it from SSHDiagnosticLog.
        if let reason = authTracker?.failureReason {
            let msg = SSHAuthenticationCoordinator.failureMessage(for: authTracker, reason: reason)
            return .authenticationFailed(msg)
        }

        let diag = SSHDiagnostic.from(error)
        let detail = diag.detail.isEmpty ? diag.summary : diag.detail
        let message = "\(diag.title): \(detail) — \(diag.suggestion)"
        if diag.title.lowercased().contains("auth") {
            return .authenticationFailed(message)
        }
        return .connectionFailed(message)
    }
}
