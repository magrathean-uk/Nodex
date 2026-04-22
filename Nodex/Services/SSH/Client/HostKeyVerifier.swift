import Foundation
import NIOCore
@preconcurrency import NIOSSH

final class HostKeyVerifier: NIOSSHClientServerAuthenticationDelegate {
    private let server: HostConfig

    init(server: HostConfig) {
        self.server = server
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

        Task { @MainActor in
            do {
                if let known = try KnownHostsStore.shared.fetch(
                    host: host,
                    port: port,
                    username: username
                ) {
                    if known.fingerprint == info.fingerprint && known.keyType == info.keyType {
                        try KnownHostsStore.shared.markSeen(
                            host: host,
                            port: port,
                            username: username
                        )
                        SSHDiagnosticLog.shared.log("HostKeyVerification: known host matched — succeeding")
                        Self.complete(promise: validationCompletePromise, result: .success(()))
                        return
                    }

                    let mismatch = HostKeyMismatchAlert(
                        id: UUID(),
                        host: host,
                        port: port,
                        username: username,
                        oldFingerprint: known.fingerprint,
                        newFingerprint: info.fingerprint,
                        keyType: info.keyType
                    )
                    HostKeyPromptCenter.shared.reportMismatch(mismatch)
                    let error = SSHError.hostKeyMismatch(
                        host: host,
                        oldFingerprint: known.fingerprint,
                        newFingerprint: info.fingerprint
                    )
                    Self.complete(promise: validationCompletePromise, result: .failure(error))
                    return
                }

                SSHDiagnosticLog.shared.log("HostKeyVerification: unknown host — requesting user trust")
                let prompt = HostKeyTrustPrompt(
                    id: UUID(),
                    host: host,
                    port: port,
                    username: username,
                    keyType: info.keyType,
                    fingerprint: info.fingerprint,
                    publicKey: info.publicKey
                )
                let trusted = await HostKeyPromptCenter.shared.requestTrust(prompt: prompt)
                if trusted {
                    try KnownHostsStore.shared.upsert(
                        host: host,
                        port: port,
                        username: username,
                        info: info
                    )
                    SSHDiagnosticLog.shared.log("HostKeyVerification: user TRUSTED host key — succeeding")
                    Self.complete(promise: validationCompletePromise, result: .success(()))
                } else {
                    SSHDiagnosticLog.shared.log("HostKeyVerification: user REJECTED host key")
                    let error = SSHError.hostKeyNotTrusted(host: host)
                    Self.complete(promise: validationCompletePromise, result: .failure(error))
                }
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
