import Foundation
import NIOCore
@preconcurrency import NIOSSH

final class HostKeyVerifier: NIOSSHClientServerAuthenticationDelegate {
    private let server: HostConfig
    private let trust: any HostKeyTrusting

    init(server: HostConfig, trust: any HostKeyTrusting = KnownHostsTrustAdapter()) {
        self.server = server
        self.trust = trust
    }

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        SSHDiagnosticLog.shared.log("HostKeyVerification: validateHostKey called")
        let host = server.hostname
        let port = server.port
        let username = server.username

        guard let info = HostKeyInfo(hostKey: hostKey) else {
            SSHDiagnosticLog.shared.log("HostKeyVerification: invalid host key")
            Self.complete(
                promise: validationCompletePromise,
                result: .failure(.connectionFailed("Invalid host key."))
            )
            return
        }

        let trust = self.trust
        Task { @MainActor in
            do {
                try await trust.validate(host: host, port: port, username: username, info: info)
                Self.complete(promise: validationCompletePromise, result: .success(()))
            } catch {
                SSHDiagnosticLog.shared.log("HostKeyVerification: error — \(error)")
                let failure = (error as? SSHError) ?? SSHError.connectionFailed(error.localizedDescription)
                Self.complete(promise: validationCompletePromise, result: .failure(failure))
            }
        }
    }

    private static func complete(promise: EventLoopPromise<Void>, result: Result<Void, SSHError>) {
        SSHDiagnosticLog.shared.log("HostKeyVerification.complete: dispatching result=\(String(describing: result)) to event loop")
        promise.futureResult.eventLoop.execute {
            switch result {
            case .success:
                promise.succeed(())
            case .failure(let error):
                promise.fail(error)
            }
        }
    }
}
