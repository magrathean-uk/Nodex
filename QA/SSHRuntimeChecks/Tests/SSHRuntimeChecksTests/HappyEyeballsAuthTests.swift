import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// D42 (lane D review): NIO's Happy Eyeballs connect runs the channel initializer once per connection attempt,
/// and starts a second attempt 250 ms after the first on a host with more than one address (A plus AAAA, or
/// round robin). Each attempt gets its own SSHAuthCompletionHandler and promise through SSHAuthPromiseBox, as
/// RealSSHExecutor.performConnect installs them, and performConnect awaits the promise of the channel the race
/// returned. A losing attempt can neither fail nor fulfil the winner's.
struct HappyEyeballsAuthTests {
    struct Attempt {
        let channel: EmbeddedChannel

        /// NIO closes a losing attempt: the channel's own close, as after a server EOF.
        func close() {
            channel._channelCore.close0(error: ChannelError.eof, mode: .all, promise: nil)
            channel.embeddedEventLoop.run()
        }

        func authenticates() {
            channel.pipeline.fireUserInboundEventTriggered(UserAuthSuccessEvent())
            channel.embeddedEventLoop.run()
        }
    }

    /// One attempt's pipeline through the box, in production order, connected.
    static func attempt(_ box: SSHAuthPromiseBox, host: HostConfig, tracker: AuthAttemptTracker?) throws -> Attempt {
        let channel = EmbeddedChannel()
        let delegate = try SSHAuthenticationCoordinator.createDelegate(for: host, tracker: tracker)
        let handler = NIOSSHHandler(
            role: .client(.init(userAuthDelegate: delegate, serverAuthDelegate: AcceptAnyHostKey())),
            allocator: channel.allocator,
            inboundChildChannelInitializer: nil
        )
        try box.installHandlers(handler, on: channel, tracker: tracker)
        try channel.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        return Attempt(channel: channel)
    }

    enum Outcome: Equatable { case pending, succeeded, failed(String) }

    /// What performConnect would see for `winner`: the auth result the box gives for that channel.
    static func outcome(of box: SSHAuthPromiseBox, for winner: Attempt) throws -> Outcome {
        let future = try #require(box.authenticationResult(for: winner.channel), "no auth result for the winner")
        let outcome = NIOLockedValueBox(Outcome.pending)
        future.whenComplete { result in
            outcome.withLockedValue {
                switch result {
                case .success: $0 = .succeeded
                case .failure(let error): $0 = .failed("\(error)")
                }
            }
        }
        winner.channel.embeddedEventLoop.run()
        return outcome.withLockedValue { $0 }
    }

    static func twoAttempts() throws -> (box: SSHAuthPromiseBox, first: Attempt, second: Attempt, cleanup: () -> Void) {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("secret", id: id)
        let host = HostConfig(authMethod: .password(keychainID: id))
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let box = SSHAuthPromiseBox()
        // The first attempt's handshake is slow; the second starts 250 ms later and is initialised after it.
        let first = try attempt(box, host: host, tracker: tracker)
        let second = try attempt(box, host: host, tracker: tracker)
        return (box, first, second, { AppCredentialStore.live.clearAuthSecret(id: id) })
    }

    /// The slow first attempt wins the race; NIO closes the second. The loser's close does not fail the
    /// winner's authentication, and the winner's success is what performConnect sees.
    @Test
    func loserClosingDoesNotFailTheWinner() throws {
        let (box, first, second, cleanup) = try Self.twoAttempts()
        defer { cleanup() }
        second.close()
        #expect(try Self.outcome(of: box, for: first) == .pending)
        first.authenticates()
        #expect(try Self.outcome(of: box, for: first) == .succeeded)
    }

    /// A losing attempt that authenticated cannot complete the winner's promise: the winner's own close
    /// before authentication is still a failure.
    @Test
    func loserAuthenticatingDoesNotFulfilTheWinner() throws {
        let (box, first, second, cleanup) = try Self.twoAttempts()
        defer { cleanup() }
        second.authenticates()
        #expect(try Self.outcome(of: box, for: first) == .pending)
        first.close()
        guard case .failed = try Self.outcome(of: box, for: first) else {
            Issue.record("the winner's close before authentication did not fail its attempt")
            return
        }
        second.close()
    }

    /// The second attempt wins (the usual Happy Eyeballs result): its own authentication is awaited, and the
    /// first attempt's later close changes nothing.
    @Test
    func secondAttemptWinning() throws {
        let (box, first, second, cleanup) = try Self.twoAttempts()
        defer { cleanup() }
        second.authenticates()
        first.close()
        #expect(try Self.outcome(of: box, for: second) == .succeeded)
    }

    /// D46 low 9: the tests above drive the box directly, so this fails if performConnect itself stops awaiting
    /// the authentication of the channel the connection race returned before it hands that channel back.
    @Test
    func performConnectAwaitsTheWinnersAuthentication() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Nodex/Services/SSH/Client/RealSSHExecutor.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "func performConnect("))
        let rest = source[start.lowerBound...]
        let end = try #require(rest.range(of: "\n    }\n"))
        let body = String(rest[..<end.lowerBound])
        let race = try #require(body.range(of: "channel = try await bootstrap.connect("))
        let lookup = try #require(body.range(of: "let authResult = authAttempts.authenticationResult(for: channel)"))
        let wait = try #require(
            body.range(of: #"try await withSSHTimeout\(\s*seconds: \d+,\s*future: authResult,"#, options: .regularExpression))
        let handBack = try #require(body.range(of: "return channel", options: .backwards))
        #expect(race.lowerBound < lookup.lowerBound)
        #expect(lookup.lowerBound < wait.lowerBound)
        #expect(wait.lowerBound < handBack.lowerBound)
        // No earlier way out with the channel (the initializer's "return channel.eventLoop..." is not one).
        #expect(body[..<wait.lowerBound].range(of: #"return channel(?!\.)"#, options: .regularExpression) == nil)
    }

    /// An error of the socket is the network's or the server's; only what the SSH library refuses is Nodex's own end.
    @Test
    func onlyAProtocolErrorCountsAsEndedByNodex() throws {
        let channel = EmbeddedChannel()
        let faults = SSHConnectionFaultHandler()
        try channel.pipeline.syncOperations.addHandler(faults)
        channel.pipeline.fireErrorCaught(IOError(errnoCode: ECONNRESET, reason: "read"))
        channel.pipeline.fireErrorCaught(ChannelError.inputClosed)
        #expect(!faults.hasFault)
        struct Refused: Error {}
        channel.pipeline.fireErrorCaught(Refused())
        #expect(faults.hasFault)
    }
}
