import Foundation

enum SSHConnectionErrorMapper {
    static func map(
        _ error: Error,
        server: HostConfig,
        authTracker: AuthAttemptTracker?
    ) -> SSHError {
        let diagLog = SSHDiagnosticLog.shared.dump()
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
