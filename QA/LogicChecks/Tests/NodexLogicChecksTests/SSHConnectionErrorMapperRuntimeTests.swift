import Foundation
import Testing

/// Compiles the app's `SSHConnectionErrorMapper` against minimal stubs and checks
/// that host-key errors survive mapping. `AppViewModel.stopForHostKeyFailure` stops automatic
/// attempts only on `.hostKeyMismatch`/`.hostKeyNotTrusted`, so rewriting them to
/// `.connectionFailed` makes the app retry a changed or rejected host key.
struct SSHConnectionErrorMapperRuntimeTests {
    /// The SSH actor cannot be built here, so its retry loop stays a source check. The AppViewModel
    /// callers (connect, reconnect backoff, poll loop, Services poll) are behaviour-checked in
    /// ConnectionLifecycleRuntimeTests.
    @Test
    func hostKeyErrorsStopCallerRetries() throws {
        let callers = [
            ("Nodex/Services/SSH/Client/RealSSHExecutor.swift", "func executeDirectWithRetry(", "\n    func ")
        ]
        for (path, start, end) in callers {
            let source = try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
            let startRange = try #require(source.range(of: start))
            let endRange = try #require(source.range(of: end, range: startRange.upperBound..<source.endIndex))
            let function = source[startRange.lowerBound..<endRange.lowerBound]
            #expect(function.contains(".hostKeyMismatch"))
            #expect(function.contains(".hostKeyNotTrusted"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func hostKeyErrorsPassThroughUnchanged() throws {
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/Services/SSH/Client/SSHConnectionErrorMapper.swift"],
            program: """
            import Foundation

            enum SSHError: Error {
                case connectionFailed(String)
                case authenticationFailed(String)
                case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
                case hostKeyNotTrusted(host: String)
            }
            struct HostConfig {}
            final class AuthAttemptTracker { var failureReason: String? = nil }
            enum SSHAuthenticationCoordinator {
                static func failureMessage(for tracker: AuthAttemptTracker?, reason: String) -> String { reason }
            }
            final class SSHDiagnosticLog {
                static let shared = SSHDiagnosticLog()
                func dump(for server: HostConfig) -> String { "" }
            }
            struct SSHDiagnostic {
                let title: String
                let detail: String
                let summary: String
                let suggestion: String
                static func from(_ error: Error) -> SSHDiagnostic {
                    switch error as? SSHError {
                    case .hostKeyMismatch:
                        return SSHDiagnostic(title: "Host Key Changed", detail: "", summary: "s", suggestion: "")
                    case .hostKeyNotTrusted:
                        return SSHDiagnostic(title: "Host Not Trusted", detail: "", summary: "s", suggestion: "")
                    default:
                        return SSHDiagnostic(title: "Connection Failed", detail: "", summary: "s", suggestion: "")
                    }
                }
            }

            func label(_ error: SSHError) -> String {
                switch error {
                case .hostKeyMismatch: return "hostKeyMismatch"
                case .hostKeyNotTrusted: return "hostKeyNotTrusted"
                case .authenticationFailed: return "authenticationFailed"
                case .connectionFailed: return "connectionFailed"
                }
            }

            let server = HostConfig()
            let mismatch = SSHConnectionErrorMapper.map(
                SSHError.hostKeyMismatch(host: "db", oldFingerprint: "a", newFingerprint: "b"),
                server: server,
                authTracker: nil
            )
            let untrusted = SSHConnectionErrorMapper.map(
                SSHError.hostKeyNotTrusted(host: "db"),
                server: server,
                authTracker: nil
            )
            let other = SSHConnectionErrorMapper.map(
                SSHError.connectionFailed("refused"),
                server: server,
                authTracker: nil
            )
            print(label(mismatch))
            print(label(untrusted))
            print(label(other))
            """
        )

        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == ["hostKeyMismatch", "hostKeyNotTrusted", "connectionFailed"])
    }
}
