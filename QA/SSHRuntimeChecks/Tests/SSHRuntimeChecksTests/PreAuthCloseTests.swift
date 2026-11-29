import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// These connections close before the server sends a host key.
final class AcceptAnyHostKey: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}

/// #18 (D39): the server closes the connection before authentication succeeds. Before any credential
/// was offered that is a connection failure (reconnect continues); once one was offered, or a rejection
/// was recorded, it is authenticationFailed (reconnect stops). The pipeline is built as
/// RealSSHExecutor.performConnect installs it: NIOSSHHandler first, which does not pass channelInactive
/// on, then the app's SSHAuthCompletionHandler, with the app's auth delegate and tracker.
struct PreAuthCloseTests {
    enum Kind: Equatable { case connectionFailed, authenticationFailed, other }
    enum Credential: String, CaseIterable, Sendable { case password, key }
    enum Before { case nothing, credentialOffered, rejectionRecorded(AuthFailureReason) }

    static func kind(_ error: SSHError) -> Kind {
        switch error {
        case .connectionFailed: return .connectionFailed
        case .authenticationFailed: return .authenticationFailed
        default: return .other
        }
    }

    /// Connects, lets `before` happen, then closes the channel the way a server's EOF does (the
    /// channel's own close: channelInactive, then the close future, no outbound close through the
    /// handlers). Returns the auth promise's error at that moment and the mapped error.
    static func serverCloses(after before: Before, credential: Credential = .password) throws
        -> (handler: Kind, mapped: Kind)
    {
        let id = "auth-\(UUID().uuidString)"
        let host: HostConfig
        switch credential {
        case .password:
            try AppCredentialStore.live.saveString("not-the-password", id: id)
            host = HostConfig(authMethod: .password(keychainID: id))
        case .key:
            try AppCredentialStore.live.saveData(
                try GeneratedKey.make(.sshKeygen(["-t", "ed25519"])).privateKey, id: id)
            host = HostConfig(authMethod: .keyData(keychainID: id))
        }
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let delegate = try SSHAuthenticationCoordinator.createDelegate(for: host, tracker: tracker)

        let channel = EmbeddedChannel()
        let promise = channel.eventLoop.makePromise(of: Void.self)
        let failure = NIOLockedValueBox<(any Error)?>(nil)
        promise.futureResult.whenFailure { error in failure.withLockedValue { $0 = error } }
        try channel.pipeline.syncOperations.addHandler(
            NIOSSHHandler(
                role: .client(.init(userAuthDelegate: delegate, serverAuthDelegate: AcceptAnyHostKey())),
                allocator: channel.allocator,
                inboundChildChannelInitializer: nil
            )
        )
        try channel.pipeline.syncOperations.addHandler(SSHAuthCompletionHandler(promise: promise, tracker: tracker))
        try channel.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()

        switch before {
        case .nothing:
            break
        case .credentialOffered:
            // NIOSSH asks the delegate for a credential once the server accepts ssh-userauth.
            let offer = channel.eventLoop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            let offered = NIOLockedValueBox(false)
            offer.futureResult.whenSuccess { value in offered.withLockedValue { $0 = value != nil } }
            delegate.nextAuthenticationType(availableMethods: .all, nextChallengePromise: offer)
            channel.embeddedEventLoop.run()
            try #require(offered.withLockedValue { $0 }, "the delegate offered no credential")
        case .rejectionRecorded(let reason):
            tracker?.markFailure(reason)
        }

        channel._channelCore.close0(error: ChannelError.eof, mode: .all, promise: nil)
        channel.embeddedEventLoop.run()

        let error = failure.withLockedValue { $0 }
        if error == nil { promise.fail(ChannelError.alreadyClosed) }  // release it; the test fails below
        let sshError = try #require(
            error as? SSHError,
            "the auth promise was \(error.map { "failed with \($0)" } ?? "still pending") after the server closed"
        )
        let mapped = SSHConnectionErrorMapper.map(sshError, server: host, authTracker: tracker)
        return (kind(sshError), kind(mapped))
    }

    /// Blocker 3: fails at once (not at the 30-second auth timeout) as a retryable connection failure.
    @Test
    func closeBeforeAnyCredentialFailsAtOnceAsAConnectionFailure() throws {
        let result = try Self.serverCloses(after: .nothing)
        #expect(result.handler == .connectionFailed)
        #expect(result.mapped == .connectionFailed)
    }

    /// Blocker 4: OpenSSH's MaxAuthTries disconnect can come before any USERAUTH_FAILURE; a close after
    /// the credential went out must not be retried with that credential.
    @Test(arguments: Credential.allCases)
    func closeAfterACredentialWasOfferedIsAnAuthenticationFailure(_ credential: Credential) throws {
        let result = try Self.serverCloses(after: .credentialOffered, credential: credential)
        #expect(result.handler == .authenticationFailed)
        #expect(result.mapped == .authenticationFailed)
    }

    @Test(arguments: [AuthFailureReason.badCredentials, .unsupportedMethod])
    func recordedRejectionStillStopsAsAuthenticationFailed(_ reason: AuthFailureReason) throws {
        let result = try Self.serverCloses(after: .rejectionRecorded(reason))
        #expect(result.handler == .authenticationFailed)
        #expect(result.mapped == .authenticationFailed)
    }
}
