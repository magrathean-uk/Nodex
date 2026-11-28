import Crypto
import Foundation
import NIOCore
import NodexCore
@preconcurrency import NIOSSH

final class HostKeyVerifier: NIOSSHClientServerAuthenticationDelegate {
    private let server: HostConfig
    private let trust: any HostKeyTrusting
    private let timing: SSHConnectTimingRecorder?

    init(
        server: HostConfig,
        trust: any HostKeyTrusting = KnownHostsTrustAdapter(),
        timing: SSHConnectTimingRecorder? = nil
    ) {
        self.server = server
        self.trust = trust
        self.timing = timing
    }

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        SSHDiagnosticLog.shared.log("HostKeyVerification: validateHostKey called")
        timing?.markStart(.hostKey)
        let host = server.hostname
        let port = server.port
        let username = server.username

        guard let info = HostKeyInfo(hostKey: hostKey) else {
            SSHDiagnosticLog.shared.log("HostKeyVerification: invalid host key")
            timing?.markEnd(.hostKey)
            Self.complete(
                promise: validationCompletePromise,
                result: .failure(.connectionFailed("Invalid host key."))
            )
            return
        }

        let trust = self.trust
        let timing = self.timing
        Task { @MainActor in
            do {
                try await trust.validate(host: host, port: port, username: username, info: info)
                timing?.markEnd(.hostKey)
                Self.complete(promise: validationCompletePromise, result: .success(()))
            } catch {
                SSHDiagnosticLog.shared.log("HostKeyVerification: error — \(error)")
                timing?.markEnd(.hostKey)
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

extension HostKeyInfo {
    init?(hostKey: NIOSSHPublicKey) {
        let openSSH = String(openSSHPublicKey: hostKey)
        let parts = openSSH.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2,
              let keyData = Data(base64Encoded: String(parts[1])) else {
            return nil
        }
        let digest = SHA256.hash(data: keyData)
        let fingerprint = normalizeSSHFingerprint("SHA256:\(Data(digest).base64EncodedString())")
        self.keyType = String(parts[0])
        self.fingerprint = fingerprint
        self.publicKey = openSSH
    }
}
