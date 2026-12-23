import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NodexCore
@preconcurrency import NIOSSH

enum AuthOfferKind {
    case password
    case key
    case none
}

enum AuthFailureReason {
    case badCredentials
    case unsupportedMethod
    /// The server accepted the credential and asks for another sign-in step.
    case furtherStepRequired
    /// The credential went out and no answer came in time.
    case noAnswer
}

final class AuthAttemptTracker: @unchecked Sendable {
    let offerKind: AuthOfferKind
    private let failureBox = NIOLockedValueBox<AuthFailureReason?>(nil)
    private let offeredBox = NIOLockedValueBox(false)
    private let acceptedBox = NIOLockedValueBox(false)

    init(offerKind: AuthOfferKind) {
        self.offerKind = offerKind
    }

    var failureReason: AuthFailureReason? {
        failureBox.withLockedValue { $0 }
    }

    /// Whether a credential went to the server on the current socket; each socket starts with none (D40).
    var credentialOffered: Bool { offeredBox.withLockedValue { $0 } }
    func markOffered() { offeredBox.withLockedValue { $0 = true } }
    /// Whether the server accepted a credential on the current socket. What fails later is not the sign-in.
    var credentialAccepted: Bool { acceptedBox.withLockedValue { $0 } }
    func markAccepted() { acceptedBox.withLockedValue { $0 = true } }
    func beginSocket() {
        offeredBox.withLockedValue { $0 = false }
        acceptedBox.withLockedValue { $0 = false }
    }

    /// The sign-in ran out of time. Once a credential went out that is an outcome of its own: another try would
    /// offer the credential again, which can mean another approval prompt or another counted failure.
    func signInTimedOut() {
        if credentialOffered { markFailure(.noAnswer) }
    }

    func markFailure(_ reason: AuthFailureReason) {
        failureBox.withLockedValue { value in
            if value == nil {
                value = reason
            }
        }
    }
}

/// What one connect signs in with, read and decrypted once. NIO can try several addresses, and each attempt gets
/// its own delegate. Never changed after it is made; NIOSSH does not mark its offers as Sendable.
struct SSHSignInOffers: @unchecked Sendable {
    fileprivate enum Kind {
        case password(NIOSSHUserAuthenticationOffer)
        case keys([NIOSSHUserAuthenticationOffer])
    }
    fileprivate let kind: Kind

    func makeDelegate(
        tracker: AuthAttemptTracker?, diagnostics: SSHDiagnosticAttempt = .unscoped
    ) -> NIOSSHClientUserAuthenticationDelegate {
        switch kind {
        case .password(let offer):
            return SSHAuthDelegate(offer: offer, tracker: tracker, diagnostics: diagnostics)
        case .keys(let offers):
            return SSHMultiOfferAuthDelegate(offers: offers, tracker: tracker, diagnostics: diagnostics)
        }
    }
}

enum SSHAuthenticationCoordinator {
    static func makeTracker(for server: HostConfig) -> AuthAttemptTracker? {
        let kind: AuthOfferKind
        switch server.authMethod {
        case .password:
            kind = .password
        case .keyFile, .keyData:
            kind = .key
        case .none:
            return nil
        }
        return AuthAttemptTracker(offerKind: kind)
    }

    static func failureMessage(
        for tracker: AuthAttemptTracker?,
        reason: AuthFailureReason
    ) -> String {
        let offer = tracker?.offerKind ?? .password
        switch (offer, reason) {
        case (.password, .unsupportedMethod):
            return "Password authentication is not allowed by this server."
        case (.key, .unsupportedMethod):
            return "Key authentication is not allowed by this server."
        case (.password, .badCredentials):
            return "Wrong username or password."
        case (.key, .badCredentials):
            return "Wrong username or private key."
        case (.password, .furtherStepRequired):
            return "The server accepted the password but asks for a further sign-in step, which Nodex does not support."
        case (.key, .furtherStepRequired):
            return "The server accepted the key but asks for a further sign-in step, which Nodex does not support."
        case (.password, .noAnswer), (.key, .noAnswer):
            return "The server did not answer the sign-in in time. Nodex does not try again by itself."
        case (.none, _):
            return "Authentication failed."
        }
    }

    /// Records why no credential is left to offer and fails the challenge with it. NIOSSH ignores a nil offer, so
    /// a server that keeps the connection open would hold the attempt until its timeout; a failed challenge
    /// reaches SSHAuthCompletionHandler as an error at once.
    static func endAttempt(
        _ challenge: EventLoopPromise<NIOSSHUserAuthenticationOffer?>,
        tracker: AuthAttemptTracker?,
        reason: AuthFailureReason
    ) {
        tracker?.markFailure(reason)
        challenge.fail(SSHError.authenticationFailed(failureMessage(for: tracker, reason: reason)))
    }

    static func createDelegate(
        for host: HostConfig,
        tracker: AuthAttemptTracker?,
        diagnostics: SSHDiagnosticAttempt = .unscoped
    ) throws -> NIOSSHClientUserAuthenticationDelegate {
        try loadOffers(for: host, diagnostics: diagnostics).makeDelegate(tracker: tracker, diagnostics: diagnostics)
    }

    /// Reads the credential and, for an encrypted key, derives its decryption key. That can take seconds, so call
    /// it off the event loop, which all connections share.
    static func loadOffers(
        for host: HostConfig,
        diagnostics: SSHDiagnosticAttempt = .unscoped
    ) throws -> SSHSignInOffers {
        diagnostics.log("createAuthDelegate: username=\(host.username) authMethod=\(host.authMethod.diagnosticDescription)")
        let credentials: any CredentialVault = AppCredentialStore.live
        switch host.authMethod {
        case .password(let id):
            let resolution = credentials.resolution(authSecretID: id, sudoSecretID: nil)
            guard resolution.hasAuthSecret, let pwd = credentials.readString(id: id) else {
                throw SSHError.connectionFailed("Password not found in Keychain")
            }
            return SSHSignInOffers(kind: .password(
                NIOSSHUserAuthenticationOffer(
                    username: host.username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: pwd))
                )
            ))
        case .keyFile(let path):
            diagnostics.log("createAuthDelegate: loading key file")
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let passphrase = credentials.readString(id: CredentialIdentifiers.authPassphrase(for: host.id))
            return try offersForKeyData(
                data,
                username: host.username,
                passphrase: passphrase,
                diagnostics: diagnostics
            )
        case .keyData(let id):
            let resolution = credentials.resolution(authSecretID: id, sudoSecretID: nil)
            guard resolution.hasAuthSecret, let keyData = credentials.readData(id: id) else {
                diagnostics.log("createAuthDelegate: key data read failed")
                throw SSHError.connectionFailed("SSH Key not found in Keychain")
            }
            let passphrase = credentials.readString(id: CredentialIdentifiers.passphraseCompanion(for: id))
            diagnostics.log("createAuthDelegate: key data read OK")
            return try offersForKeyData(
                keyData,
                username: host.username,
                passphrase: passphrase,
                diagnostics: diagnostics
            )
        case .none:
            throw SSHError.connectionFailed("No sign-in method configured")
        }
    }

    private static func offersForKeyData(
        _ data: Data,
        username: String,
        passphrase: String?,
        diagnostics: SSHDiagnosticAttempt
    ) throws -> SSHSignInOffers {
        diagnostics.log("offersForKeyData: parsing key material")
        let keys: [NIOSSHPrivateKey]
        do {
            keys = try SSHKeyMaterialParser.parseKeyVariants(data, passphrase: passphrase)
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            throw SSHError.connectionFailed(
                "This private key is encrypted. Enter its passphrase and try again."
            )
        } catch {
            diagnostics.log("offersForKeyData: parse failed")
            throw SSHError.connectionFailed(
                "Could not parse SSH key: \(error.localizedDescription)"
            )
        }
        diagnostics.log("offersForKeyData: parsed \(keys.count) key variant(s)")
        guard !keys.isEmpty else {
            throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
        }
        let offers = keys.map { key in
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "ssh-connection",
                offer: .privateKey(.init(privateKey: key))
            )
        }
        return SSHSignInOffers(kind: .keys(offers))
    }
}

final class SSHAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let offer: NIOSSHUserAuthenticationOffer
    private let tracker: AuthAttemptTracker?
    private let diagnostics: SSHDiagnosticAttempt
    private var didOffer = false
    private var needsFurtherStep = false

    init(offer: NIOSSHUserAuthenticationOffer, tracker: AuthAttemptTracker?, diagnostics: SSHDiagnosticAttempt = .unscoped) {
        self.offer = offer
        self.tracker = tracker
        self.diagnostics = diagnostics
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        self.diagnostics.log("SSHAuthDelegate.nextAuth: didOffer=\(self.didOffer) available=\(availableMethods.rawValue)")
        nextChallengePromise.futureResult.eventLoop.execute {
            if self.needsFurtherStep {
                self.diagnostics.log("SSHAuthDelegate.nextAuth: accepted, but a further step is required, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .furtherStepRequired)
                return
            }

            // The first call always lists every method; the server's own list comes with its rejection.
            if !self.supports(availableMethods) {
                self.diagnostics.log("SSHAuthDelegate.nextAuth: method not supported, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .unsupportedMethod)
                return
            }

            if self.didOffer {
                self.diagnostics.log("SSHAuthDelegate.nextAuth: already offered, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .badCredentials)
                return
            }

            self.didOffer = true
            self.tracker?.markOffered()
            self.diagnostics.log("SSHAuthDelegate.nextAuth: offering auth")
            nextChallengePromise.succeed(self.offer)
        }
    }

    func lastOfferWasPartiallySuccessful() {
        needsFurtherStep = true
    }

    private func supports(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> Bool {
        switch offer.offer {
        case .password:
            return methods.contains(.password)
        case .privateKey:
            return methods.contains(.publicKey)
        case .hostBased:
            return methods.contains(.hostBased)
        case .none:
            return true
        }
    }
}

final class SSHMultiOfferAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private var remainingOffers: [NIOSSHUserAuthenticationOffer]
    private var needsFurtherStep = false
    private let tracker: AuthAttemptTracker?
    private let diagnostics: SSHDiagnosticAttempt

    init(offers: [NIOSSHUserAuthenticationOffer], tracker: AuthAttemptTracker?, diagnostics: SSHDiagnosticAttempt = .unscoped) {
        self.remainingOffers = offers
        self.tracker = tracker
        self.diagnostics = diagnostics
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        self.diagnostics.log("SSHMultiOfferDelegate.nextAuth: remaining=\(self.remainingOffers.count) available=\(availableMethods.rawValue)")
        nextChallengePromise.futureResult.eventLoop.execute {
            if self.needsFurtherStep {
                self.diagnostics.log("SSHMultiOfferDelegate.nextAuth: accepted, but a further step is required, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .furtherStepRequired)
                return
            }
            guard availableMethods.contains(.publicKey) else {
                self.diagnostics.log("SSHMultiOfferDelegate.nextAuth: .publicKey NOT available, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .unsupportedMethod)
                return
            }
            guard !self.remainingOffers.isEmpty else {
                self.diagnostics.log("SSHMultiOfferDelegate.nextAuth: no more offers, ending the attempt")
                SSHAuthenticationCoordinator.endAttempt(nextChallengePromise, tracker: self.tracker, reason: .badCredentials)
                return
            }
            let offer = self.remainingOffers.removeFirst()
            self.tracker?.markOffered()
            self.diagnostics.log("SSHMultiOfferDelegate.nextAuth: offering key \(Self.algorithm(of: offer)) (remaining after=\(self.remainingOffers.count))")
            nextChallengePromise.succeed(offer)
        }
    }

    func lastOfferWasPartiallySuccessful() {
        needsFurtherStep = true
    }

    /// The signature algorithm an offer uses, for the log.
    private static func algorithm(of offer: NIOSSHUserAuthenticationOffer) -> String {
        guard case .privateKey(let key) = offer.offer else { return "unknown" }
        return key.publicKey.algorithmName
    }
}

/// Each connection attempt's authentication promise, kept by the attempt's channel. NIO's Happy Eyeballs connect
/// runs the channel initializer once per attempt (a host with more than one address whose first handshake takes
/// over 250 ms gets a second attempt), so performConnect awaits the promise of the channel the race returned: a
/// losing attempt's close or success cannot complete it (D42).
final class SSHAuthPromiseBox: @unchecked Sendable {
    private let attempts = NIOLockedValueBox<[(channel: Channel, promise: EventLoopPromise<Void>)]>([])

    /// One attempt's pipeline: the SSH handler, then the attempt's own SSHAuthCompletionHandler, which leaves after
    /// the sign-in, and the SSHConnectionFaultHandler, which stays.
    func installHandlers(
        _ sshHandler: NIOSSHHandler,
        on channel: Channel,
        tracker: AuthAttemptTracker?,
        diagnostics: SSHDiagnosticAttempt = .unscoped
    ) throws {
        let promise = channel.eventLoop.makePromise(of: Void.self)
        do {
            try channel.pipeline.syncOperations.addHandler(sshHandler)
            try channel.pipeline.syncOperations.addHandler(SSHAuthCompletionHandler(promise: promise, tracker: tracker, diagnostics: diagnostics))
            try channel.pipeline.syncOperations.addHandler(SSHConnectionFaultHandler())
        } catch {
            promise.fail(error)
            throw error
        }
        attempts.withLockedValue { $0.append((channel, promise)) }
    }

    /// The authentication result of the attempt whose channel this is; nil for a channel set up elsewhere.
    func authenticationResult(for channel: Channel) -> EventLoopFuture<Void>? {
        attempts.withLockedValue { attempts in attempts.first { $0.channel === channel }?.promise.futureResult }
    }
}

/// Remembers that the SSH library ended the connection because of what the server sent. A connection that the network
/// or the server ended reports an error of the socket, or none.
final class SSHConnectionFaultHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private let fault = NIOLockedValueBox(false)
    var hasFault: Bool { fault.withLockedValue { $0 } }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !(error is IOError) && !(error is ChannelError) { fault.withLockedValue { $0 = true } }
        context.fireErrorCaught(error)
    }
}

/// Listens for `UserAuthSuccessEvent` in the NIO pipeline and fulfils a promise when auth completes.
/// This lets `performConnect` wait until SSH authentication is fully done before returning the channel.
final class SSHAuthCompletionHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    private let promise: EventLoopPromise<Void>
    private let tracker: AuthAttemptTracker?
    private let diagnostics: SSHDiagnosticAttempt
    private var completed = false

    init(promise: EventLoopPromise<Void>, tracker: AuthAttemptTracker?, diagnostics: SSHDiagnosticAttempt = .unscoped) {
        self.promise = promise
        self.tracker = tracker
        self.diagnostics = diagnostics
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        self.diagnostics.log("SSHAuthCompletionHandler: event=\(String(describing: type(of: event)))")
        if event is UserAuthSuccessEvent {
            guard !completed else { return }
            completed = true
            tracker?.markAccepted()
            self.diagnostics.log("SSHAuthCompletionHandler: AUTH SUCCESS — fulfilling promise")
            promise.succeed(())
            _ = context.pipeline.syncOperations.removeHandler(self)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.diagnostics.log("SSHAuthCompletionHandler: ERROR — \(error)")
        guard !completed else {
            context.fireErrorCaught(error)
            return
        }
        completed = true
        // A read error (ECONNRESET) ends the attempt as a close does (D40); a host-key failure keeps its own.
        switch error as? SSHError {
        case .hostKeyMismatch?, .hostKeyNotTrusted?, .hostKeyStoreFailed?: promise.fail(error)
        default: promise.fail(rejection() ?? error)
        }
        context.fireErrorCaught(error)
    }

    /// NIOSSHHandler, in front of this handler, does not pass channelInactive on: watch the close (#18).
    /// The tracker outlives this socket in the cached connection: a replacement starts with no offer (D40).
    func handlerAdded(context: ChannelHandlerContext) {
        tracker?.beginSocket()
        let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
        context.channel.closeFuture.whenComplete { _ in handler.value.channelClosed() }
    }

    private func channelClosed() {
        self.diagnostics.log("SSHAuthCompletionHandler: channel closed (completed=\(self.completed))")
        guard !completed else { return }
        completed = true
        promise.fail(rejection() ?? SSHError.connectionFailed(
            "The server closed the connection before sign-in completed."
        ))
    }

    /// Before a credential went out, the transport ending (MaxStartups, fail2ban, sshd restarting) is a
    /// retryable connection failure. After, it is a rejection: OpenSSH's MaxAuthTries disconnect can precede
    /// USERAUTH_FAILURE, and a retry would offer the rejected credential again (D39, D40).
    private func rejection() -> SSHError? {
        guard let reason = tracker?.failureReason ?? (tracker?.credentialOffered == true ? .badCredentials : nil)
        else { return nil }
        return .authenticationFailed(SSHAuthenticationCoordinator.failureMessage(for: tracker, reason: reason))
    }
}
