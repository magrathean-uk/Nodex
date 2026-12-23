import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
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

    /// The real client and server handlers exchange packets in memory. No clock advances, so only the server's
    /// answer can end the attempt.
    @Test(arguments: [
        (true, "Wrong username or password."),
        (false, "Password authentication is not allowed by this server."),
    ])
    func rejectionIsReportedWhileTheServerKeepsTheConnectionOpen(acceptsPasswords: Bool, expected: String) throws {
        let id = "auth-\(UUID().uuidString)"
        try AppCredentialStore.live.saveString("not-the-password", id: id)
        defer { AppCredentialStore.live.clearAuthSecret(id: id) }
        let host = HostConfig(authMethod: .password(keychainID: id))
        let tracker = SSHAuthenticationCoordinator.makeTracker(for: host)
        let client = try PreAuthCloseTests.socket(for: host, tracker: tracker)

        let server = EmbeddedChannel()
        let configuration = SSHServerConfiguration(
            hostKeys: [NIOSSHPrivateKey(ed25519Key: .init())],
            userAuthDelegate: RejectingServer(acceptsPasswords: acceptsPasswords))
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

        #expect(client.channel.isActive)
        let error = client.failure.withLockedValue { $0 }
        if error == nil { client.promise.fail(ChannelError.alreadyClosed) }  // release it; the test fails below
        let failure = try #require(error, "the rejection was not reported")
        guard case .authenticationFailed(let message) = SSHConnectionErrorMapper.map(
            failure, server: host, authTracker: tracker)
        else {
            Issue.record("the rejection was not mapped to an authentication failure")
            return
        }
        #expect(message == expected)
        _ = try? client.channel.finish()
        _ = try? server.finish()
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
