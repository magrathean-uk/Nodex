import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Issue #26 item 5 (D74): one server's connect wiped every server's diagnostics (one shared log, reset per
/// connect), so the onboarding test, its Cancel & Show Log and the diagnostics report could show another
/// attempt's lines. performConnect now begins its own server's log and hands that attempt to the auth
/// coordinator and the host-key verifier; the display sites dump their server's lines.
struct DiagnosticIsolationTests {
    /// The trust adapter (HostKeyTrusting.swift) logs through the shared log with no attempt of its own.
    struct LoggingTrust: HostKeyTrusting {
        let line: String
        @MainActor
        func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws {
            SSHDiagnosticLog.shared.log(line)
        }
    }

    static func offer(_ delegate: NIOSSHClientUserAuthenticationDelegate) {
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
        delegate.nextAuthenticationType(availableMethods: .all, nextChallengePromise: promise)
        loop.run()
        _ = try? promise.futureResult.wait()
    }

    @Test
    func twoServersConnectingTogetherKeepTheirOwnLines() async throws {
        let secret = "diag-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("secret", id: secret)
        defer { AppCredentialStore.live.clearAuthSecret(id: secret) }
        let alpha = HostConfig(hostname: "alpha-\(UUID().uuidString).example", authMethod: .password(keychainID: secret))
        let beta = HostConfig(hostname: "beta-\(UUID().uuidString).example", authMethod: .password(keychainID: secret))

        // Alpha's connect starts, then beta's starts while alpha's is still authenticating.
        let a = SSHDiagnosticLog.shared.begin(for: alpha)
        a.log("alpha-connect")
        let alphaDelegate = try SSHAuthenticationCoordinator.createDelegate(for: alpha, tracker: nil, diagnostics: a)
        let b = SSHDiagnosticLog.shared.begin(for: beta)
        b.log("beta-connect")
        // Alpha's handshake goes on: its host-key check and its credential offer.
        let verifier = HostKeyVerifier(
            server: alpha, trust: LoggingTrust(line: "alpha-trust-adapter"), diagnostics: a)
        let hostKey = NIOSSHPrivateKey(ed25519Key: .init()).publicKey
        let loop = AuthTimeoutPauseTests.group.next()
        let validated = loop.makePromise(of: Void.self)
        loop.execute { verifier.validateHostKey(hostKey: hostKey, validationCompletePromise: validated) }
        try await validated.futureResult.get()
        Self.offer(alphaDelegate)

        let alphaLines = SSHDiagnosticLog.shared.dump(for: alpha)
        let betaLines = SSHDiagnosticLog.shared.dump(for: beta)
        for line in ["alpha-connect", "createAuthDelegate:", "alpha-trust-adapter", "HostKeyVerification.complete",
                     "SSHAuthDelegate.nextAuth: offering auth"] {
            #expect(alphaLines.contains(line), "alpha's log lacks \(line): \(alphaLines)")
        }
        #expect(betaLines.contains("beta-connect"))
        for line in ["alpha-connect", "alpha-trust-adapter", "offering auth"] {
            #expect(!betaLines.contains(line), "beta's log has alpha's \(line)")
        }
        // The error alpha's connect reports carries no server's lines: they are read from the log alone.
        let error = SSHConnectionErrorMapper.map(SSHError.connectionFailed("refused"), server: alpha, authTracker: nil)
        #expect(!"\(error)".contains("alpha-connect"))
        #expect(!"\(error)".contains("beta-connect"))
    }
}
