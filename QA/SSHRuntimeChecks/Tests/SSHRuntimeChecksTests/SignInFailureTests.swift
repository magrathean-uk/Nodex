import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
import NIOPosix
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// What the user is told when a connect fails: a rejected credential, a server that takes no password and a
/// host that cannot be reached are three different things, and a rejection is reported as soon as it is known.
struct SignInFailureTests {
    /// Rejects every credential, names the methods it takes and leaves the connection open.
    struct RejectingServer: NIOSSHServerUserAuthenticationDelegate {
        let acceptsPasswords: Bool
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
            acceptsPasswords ? [.publicKey, .password] : .publicKey
        }
        func requestReceived(
            request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
        ) {
            responsePromise.succeed(.failure)
        }
    }

    /// Accepts the first credential and asks for one of `remaining` as well.
    struct SecondStepServer: NIOSSHServerUserAuthenticationDelegate {
        let remaining: NIOSSHAvailableUserAuthenticationMethods
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { [.publicKey, .password] }
        func requestReceived(
            request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
        ) {
            responsePromise.succeed(.partialSuccess(remainingMethods: remaining))
        }
    }

    @Test(arguments: [
        (true, "Wrong username or password."),
        (false, "Password authentication is not allowed by this server."),
    ])
    func rejectionIsReportedWhileTheServerKeepsTheConnectionOpen(acceptsPasswords: Bool, expected: String) throws {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("not-the-password", id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let message = try Self.failureMessage(
            signingInTo: RejectingServer(acceptsPasswords: acceptsPasswords),
            host: HostConfig(authMethod: .password(keychainID: id)))
        #expect(message == expected)
    }

    /// A credential the server has just accepted is not called wrong or not allowed, whichever comes first and
    /// also when the server asks for the same method once more.
    @Test(arguments: [true, false])
    func acceptedCredentialWithAFurtherStepIsNotReportedAsRejected(passwordComesNext: Bool) throws {
        let server = SecondStepServer(remaining: passwordComesNext ? .password : .publicKey)
        let id = "auth-\(UUID().uuidString)"
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        try AppCredentialStore.live.saveString("example", id: id)
        #expect(
            try Self.failureMessage(
                signingInTo: server,
                host: HostConfig(authMethod: .password(keychainID: id)))
                == "The server accepted the password but asks for a further sign-in step, which Nodex does not support.")

        let keyID = "auth-\(UUID().uuidString)"
        defer { AppCredentialStore.live.clearAuthSecret(id: keyID) }
        try AppCredentialStore.live.saveData(
            try GeneratedKey.make(.sshKeygen(["-t", "ed25519"])).privateKey, id: keyID)
        #expect(
            try Self.failureMessage(
                signingInTo: server,
                host: HostConfig(authMethod: .keyData(keychainID: keyID)))
                == "The server accepted the key but asks for a further sign-in step, which Nodex does not support.")
    }

    /// No answer to a credential that went out ends the attempts: a retry would send it again. Before any
    /// credential the same timeout stays a connection failure, which is retried.
    @Test
    func timeoutAfterTheCredentialIsASignInOutcome() throws {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("example", id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let host = HostConfig(authMethod: .password(keychainID: id))
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let socket = try PreAuthCloseTests.socket(for: host, tracker: tracker)

        let early = SSHConnectionErrorMapper.map(SSHError.timeout, server: host, authTracker: tracker)
        #expect(PreAuthCloseTests.kind(early) == .connectionFailed)
        try socket.offerCredential()
        guard case .authenticationFailed(let message) = SSHConnectionErrorMapper.map(
            SSHError.timeout, server: host, authTracker: tracker)
        else {
            Issue.record("a timeout after the offer was not mapped to a sign-in outcome")
            return
        }
        #expect(message.hasPrefix("The server did not answer the sign-in in time."), "\(message)")
        socket.serverCloses()
    }

    /// A key that cannot be read never reached the server, so nothing may call the user name or the password wrong.
    @Test
    func unreadableKeyIsNotReportedAsAWrongPassword() throws {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveData(Data("not a key".utf8), id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let host = HostConfig(authMethod: .keyData(keychainID: id))
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let error = try #require(throws: SSHError.self) {
            _ = try SSHAuthenticationCoordinator.createDelegate(for: host, tracker: tracker)
        }
        guard case .connectionFailed(let message) = SSHConnectionErrorMapper.map(error, server: host, authTracker: tracker)
        else {
            Issue.record("an unreadable key was mapped to a sign-in outcome")
            return
        }
        #expect(message.contains("Could not parse SSH key"), "\(message)")
        #expect(!message.contains("Wrong username"), "\(message)")
    }

    /// The message of a sign-in that fails: the real client and server handlers exchange packets in memory. No
    /// clock advances, so only the server's answer can end the attempt.
    static func failureMessage(
        signingInTo authentication: any NIOSSHServerUserAuthenticationDelegate, host: HostConfig
    ) throws -> String {
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let client = try PreAuthCloseTests.socket(for: host, tracker: tracker)

        let server = EmbeddedChannel()
        let configuration = SSHServerConfiguration(
            hostKeys: [NIOSSHPrivateKey(ed25519Key: .init())], userAuthDelegate: authentication)
        try server.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .server(configuration), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try server.connect(to: SocketAddress(ipAddress: "192.0.2.2", port: 22)).wait()

        for _ in 0..<100 {
            client.channel.embeddedEventLoop.run()
            if client.failure.withLockedValue({ $0 }) != nil { break }
            server.embeddedEventLoop.run()
            while case .byteBuffer(let packet)? = try client.channel.readOutbound(as: IOData.self) {
                try server.writeInbound(packet)
            }
            while case .byteBuffer(let packet)? = try server.readOutbound(as: IOData.self) {
                try client.channel.writeInbound(packet)
            }
        }

        // The app ended the attempt, not the server, and it leaves no connection open behind the error.
        #expect(server.isActive)
        #expect(!client.channel.isActive)
        let error = client.failure.withLockedValue { $0 }
        if error == nil { client.promise.fail(ChannelError.alreadyClosed) }  // release it; the test fails below
        let failure = try #require(error, "the rejection was not reported")
        _ = try? client.channel.finish()
        _ = try? server.finish()
        guard case .authenticationFailed(let message) = SSHConnectionErrorMapper.map(
            failure, server: host, authTracker: tracker)
        else {
            Issue.record("the rejection was not mapped to an authentication failure")
            return ""
        }
        return message
    }

    /// NIO wraps what went wrong for each address it tried. The user gets that cause: a closed port, or the
    /// missing credential that stopped the connection before it opened.
    @Test
    func failedConnectNamesItsCause() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { group.shutdownGracefully { _ in } }
        let listener = try await ServerBootstrap(group: group).bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(listener.localAddress?.port)
        try await listener.close().get()

        func message(_ bootstrap: ClientBootstrap) async throws -> String {
            let result: Result<Channel, any Error>
            do {
                result = .success(try await bootstrap.connect(host: "127.0.0.1", port: port).get())
            } catch {
                result = .failure(error)
            }
            guard case .failure(let error) = result else { return "connected" }
            _ = try #require(error as? NIOConnectionError)
            let host = HostConfig(authMethod: .none)
            guard case .connectionFailed(let message) = SSHConnectionErrorMapper.map(error, server: host, authTracker: nil)
            else { return "other" }
            return message
        }
        #expect(try await message(ClientBootstrap(group: group)).hasPrefix("Connection Refused"))
        let withoutCredential = ClientBootstrap(group: group).channelInitializer { channel in
            channel.eventLoop.makeFailedFuture(SSHError.connectionFailed("Password not found in Keychain"))
        }
        #expect(try await message(withoutCredential).hasPrefix("Missing Credentials"))
    }

    /// The connect log always names the sign-in method. Neither it nor the word "auth" may reach the message of a
    /// connect that never got as far as a credential: screens read that word as a wrong password.
    @Test
    func unreachableHostsAreNotReportedAsCredentialFailures() {
        let host = HostConfig(hostname: "down-\(UUID().uuidString).example", authMethod: .none)
        SSHDiagnosticLog.shared.begin(for: host).log("performConnect: auth=password")
        let cases: [(any Error, String)] = [
            (IOError(errnoCode: ECONNREFUSED, reason: "connect"), "Connection Refused"),
            (IOError(errnoCode: ETIMEDOUT, reason: "connect"), "Connection Timed Out"),
            (IOError(errnoCode: EHOSTUNREACH, reason: "connect"), "Host Unreachable"),
            (ChannelError.connectTimeout(.seconds(30)), "Connection Timed Out"),
            (ChannelError.eof, "Connection Closed"),
        ]
        for (error, title) in cases {
            guard case .connectionFailed(let message) = SSHConnectionErrorMapper.map(error, server: host, authTracker: nil)
            else {
                Issue.record("\(error) was not mapped to a connection failure")
                continue
            }
            #expect(message.hasPrefix(title), "\(message)")
            #expect(!message.lowercased().contains("auth"), "\(message)")
            #expect(!message.contains("\n"), "\(message)")
        }
    }
}
