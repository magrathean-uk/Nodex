import Foundation

enum SSHConnectionErrorMapper {
    static func map(
        _ error: Error,
        server: HostConfig,
        authTracker: AuthAttemptTracker?
    ) -> SSHError {
        // Host-key decisions must reach callers unchanged: reconnect and the
        // mismatch/untrusted UI only stop on these cases.
        if let sshError = error as? SSHError {
            switch sshError {
            case .hostKeyMismatch, .hostKeyNotTrusted:
                return sshError
            default:
                break
            }
        }

        let diagLog = SSHDiagnosticLog.shared.dump(for: server)
        if let reason = authTracker?.failureReason {
            let msg = SSHAuthenticationCoordinator.failureMessage(for: authTracker, reason: reason)
            return .authenticationFailed("\(msg)\n\n--- SSH Log ---\n\(diagLog)")
        }

        let diag = SSHDiagnostic.from(error)
        let detail = diag.detail.isEmpty ? diag.summary : diag.detail
        let message = "\(diag.title): \(detail) — \(diag.suggestion)"
        if diag.title.lowercased().contains("auth") {
            return .authenticationFailed("\(message)\n\n--- SSH Log ---\n\(diagLog)")
        }
        return .connectionFailed("\(message)\n\n--- SSH Log ---\n\(diagLog)")
    }
}
