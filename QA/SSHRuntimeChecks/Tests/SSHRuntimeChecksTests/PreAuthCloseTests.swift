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

/// #18 (D39, D40): the transport ends before authentication succeeds. Before any credential was offered
/// on that socket it is a connection failure (reconnect continues); once one was offered, or a rejection
/// was recorded, it is authenticationFailed (reconnect stops), whether the socket closed cleanly or NIO
/// first delivered a read error (ECONNRESET) through errorCaught. The pipeline is built as
/// RealSSHExecutor.performConnect installs it: NIOSSHHandler first, which does not pass channelInactive
/// on, then the app's SSHAuthCompletionHandler, with the app's auth delegate and tracker.
struct PreAuthCloseTests {
    enum Kind: Equatable { case connectionFailed, authenticationFailed, hostKey, other }
    enum Credential: String, CaseIterable, Sendable { case password, key }
    enum Before {
        case nothing, credentialOffered, rejectionRecorded(AuthFailureReason)
        /// A replacement socket opened through the cached connection (the same tracker) after the
        /// earlier socket offered its credential, authenticated and dropped.
        case replacementOfOfferedSocket
    }

    static let connectionReset = IOError(errnoCode: ECONNRESET, reason: "read(descriptor:pointer:size:)")

    static func kind(_ error: any Error) -> Kind {
        switch error as? SSHError {
        case .connectionFailed?: return .connectionFailed
        case .authenticationFailed?: return .authenticationFailed
        case .hostKeyMismatch?, .hostKeyNotTrusted?: return .hostKey
        default: return .other
        }
    }

    struct Socket {
        let channel: EmbeddedChannel
        let delegate: NIOSSHClientUserAuthenticationDelegate
        let promise: EventLoopPromise<Void>
        let failure: NIOLockedValueBox<(any Error)?>

        /// NIOSSH asks the delegate for a credential once the server accepts ssh-userauth.
        func offerCredential() throws {
            let offer = channel.eventLoop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            let offered = NIOLockedValueBox(false)
            offer.futureResult.whenSuccess { value in offered.withLockedValue { $0 = value != nil } }
            delegate.nextAuthenticationType(availableMethods: .all, nextChallengePromise: offer)
            channel.embeddedEventLoop.run()
            try #require(offered.withLockedValue { $0 }, "the delegate offered no credential")
        }

        /// The server's EOF: the channel's own close (channelInactive, then the close future), no outbound
        /// close through the handlers.
        func serverCloses() {
            channel._channelCore.close0(error: ChannelError.eof, mode: .all, promise: nil)
            channel.embeddedEventLoop.run()
        }
    }

    /// One socket's pipeline in production order, connected, with a fresh delegate for `host`.
    static func socket(for host: HostConfig, tracker: AuthAttemptTracker?) throws -> Socket {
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
        return Socket(channel: channel, delegate: delegate, promise: promise, failure: failure)
    }

    /// Lets `before` happen, delivers `error` through errorCaught first when given (as NIO does for a
    /// failed socket read before it closes), then closes the channel as a server's EOF does. Returns the
    /// auth promise's error at that moment and the mapped error.
    static func serverCloses(
        after before: Before, credential: Credential = .password, error readError: (any Error)? = nil
    ) throws -> (handler: Kind, mapped: Kind) {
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

        if case .replacementOfOfferedSocket = before {
            let earlier = try socket(for: host, tracker: tracker)
            try earlier.offerCredential()
            earlier.channel.pipeline.fireUserInboundEventTriggered(UserAuthSuccessEvent())
            earlier.channel.embeddedEventLoop.run()
            earlier.serverCloses()
        }
        let socket = try socket(for: host, tracker: tracker)
        switch before {
        case .nothing, .replacementOfOfferedSocket:
            break
        case .credentialOffered:
            try socket.offerCredential()
        case .rejectionRecorded(let reason):
            tracker?.markFailure(reason)
        }
        if let readError {
            socket.channel.pipeline.fireErrorCaught(readError)
            socket.channel.embeddedEventLoop.run()
        }
        socket.serverCloses()

        let error = socket.failure.withLockedValue { $0 }
        if error == nil { socket.promise.fail(ChannelError.alreadyClosed) }  // release it; the test fails below
        let failure = try #require(error, "the auth promise was still pending after the server closed")
        let mapped = SSHConnectionErrorMapper.map(failure, server: host, authTracker: tracker)
        return (kind(failure), kind(mapped))
    }

    /// Fails at once (not at the 30-second auth timeout) as a retryable connection failure.
    @Test
    func closeBeforeAnyCredentialFailsAtOnceAsAConnectionFailure() throws {
        let result = try Self.serverCloses(after: .nothing)
        #expect(result.handler == .connectionFailed)
        #expect(result.mapped == .connectionFailed)
    }

    /// OpenSSH's MaxAuthTries disconnect can come before any USERAUTH_FAILURE; a close after the credential
    /// went out must not be retried with that credential.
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

    /// Round-2 blocker 4 (D40): a read error (ECONNRESET) that NIO delivers through errorCaught before the
    /// close, after a credential went out, is a rejection too.
    @Test(arguments: Credential.allCases)
    func readErrorAfterACredentialWasOfferedIsAnAuthenticationFailure(_ credential: Credential) throws {
        let result = try Self.serverCloses(after: .credentialOffered, credential: credential, error: Self.connectionReset)
        #expect(result.handler == .authenticationFailed)
        #expect(result.mapped == .authenticationFailed)
    }

    /// Before any offer the same read error stays a retryable connection failure, and a host-key failure
    /// delivered through errorCaught keeps its own classification even after an offer.
    @Test
    func readErrorBeforeAnOfferAndHostKeyFailuresKeepTheirClassification() throws {
        #expect(try Self.serverCloses(after: .nothing, error: Self.connectionReset).mapped == .connectionFailed)
        let changed = SSHError.hostKeyMismatch(host: "h", oldFingerprint: "SHA256:old", newFingerprint: "SHA256:new")
        let result = try Self.serverCloses(after: .credentialOffered, error: changed)
        #expect(result.handler == .hostKey)
        #expect(result.mapped == .hostKey)
    }

    /// A background check that stops waiting asks the tracker how far the sign-in got. A credential that was
    /// accepted is not one without an answer, and a replacement socket starts anew.
    @Test
    func trackerKeepsAnAcceptedCredentialApartFromAnUnansweredOne() throws {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("example", id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let host = HostConfig(authMethod: .password(keychainID: id))
        let tracker = try #require(SSHAuthenticationCoordinator.makeTracker(for: host))
        let socket = try Self.socket(for: host, tracker: tracker)
        #expect(!tracker.credentialOffered)
        try socket.offerCredential()
        #expect(tracker.credentialOffered && !tracker.credentialAccepted)
        socket.channel.pipeline.fireUserInboundEventTriggered(UserAuthSuccessEvent())
        socket.channel.embeddedEventLoop.run()
        #expect(tracker.credentialAccepted)
        socket.serverCloses()
        #expect(tracker.failureReason == nil)

        let replacement = try Self.socket(for: host, tracker: tracker)
        #expect(!tracker.credentialOffered && !tracker.credentialAccepted)
        replacement.serverCloses()
    }

    /// Round-2 medium 5 (D40): the offer belongs to one socket. A replacement socket opened through the
    /// cached connection after the earlier one offered its credential starts with none, so its close before
    /// authentication (MaxStartups) is a retryable connection failure.
    @Test
    func replacementSocketDoesNotInheritTheEarlierSocketsOffer() throws {
        let result = try Self.serverCloses(after: .replacementOfOfferedSocket)
        #expect(result.handler == .connectionFailed)
        #expect(result.mapped == .connectionFailed)
    }
}
