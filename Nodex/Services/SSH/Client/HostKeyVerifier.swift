import Crypto
import Foundation
import NIOCore
import NodexCore
@preconcurrency import NIOSSH

final class HostKeyVerifier: NIOSSHClientServerAuthenticationDelegate {
    private let server: HostConfig
    private let trust: any HostKeyTrusting
    private let timing: SSHConnectTimingRecorder?
    private let userRejected: (@MainActor @Sendable (SSHError) -> Void)?
    private let pause: SSHTimeoutPause?
    private let diagnostics: SSHDiagnosticAttempt

    init(
        server: HostConfig,
        trust: any HostKeyTrusting = KnownHostsTrustAdapter(),
        timing: SSHConnectTimingRecorder? = nil,
        userRejected: (@MainActor @Sendable (SSHError) -> Void)? = nil,
        pause: SSHTimeoutPause? = nil,
        diagnostics: SSHDiagnosticAttempt = .unscoped
    ) {
        self.server = server
        self.trust = trust
        self.timing = timing
        self.userRejected = userRejected
        self.pause = pause
        self.diagnostics = diagnostics
    }

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        diagnostics.log("HostKeyVerification: validateHostKey called")
        timing?.markStart(.hostKey)
        let host = server.hostname
        let port = server.port
        let username = server.username

        guard let info = HostKeyInfo(hostKey: hostKey) else {
            diagnostics.log("HostKeyVerification: invalid host key")
            timing?.markEnd(.hostKey)
            Self.complete(
                promise: validationCompletePromise,
                diagnostics: diagnostics,
                result: .failure(.connectionFailed("Invalid host key."))
            )
            return
        }

        let trust = self.trust
        let timing = self.timing
        let userRejected = self.userRejected
        let pause = self.pause
        let diagnostics = self.diagnostics
        // The auth timeout stops while the key is checked: the check can wait on the user's trust prompt (D74).
        let check = pause?.begin()
        let task = Task { @MainActor in
            do {
                // The calling gate's hold crosses the event-loop hop to the trust prompt (D40); the adapter's
                // lines go to this attempt's server (D74).
                try await SSHDiagnosticLog.$current.withValue(diagnostics) {
                    try await HostKeyHoldCheck.$userRejected.withValue(userRejected) {
                        try await trust.validate(host: host, port: port, username: username, info: info)
                    }
                }
                timing?.markEnd(.hostKey)
                check.map { pause?.end($0) }
                Self.complete(promise: validationCompletePromise, diagnostics: diagnostics, result: .success(()))
            } catch {
                diagnostics.log("HostKeyVerification: error — \(error)")
                timing?.markEnd(.hostKey)
                check.map { pause?.end($0) }
                let failure = (error as? SSHError) ?? SSHError.connectionFailed(error.localizedDescription)
                Self.complete(promise: validationCompletePromise, diagnostics: diagnostics, result: .failure(failure))
            }
        }
        if let check { pause?.track(check, task) }
    }

    private static func complete(
        promise: EventLoopPromise<Void>,
        diagnostics: SSHDiagnosticAttempt,
        result: Result<Void, SSHError>
    ) {
        diagnostics.log("HostKeyVerification.complete: dispatching result=\(String(describing: result)) to event loop")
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
