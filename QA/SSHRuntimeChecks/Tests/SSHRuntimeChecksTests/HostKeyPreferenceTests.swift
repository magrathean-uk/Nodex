import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Records the type of the key the server presents.
final class RecordingHostKey: NIOSSHClientServerAuthenticationDelegate, Sendable {
    let keyType = NIOLockedValueBox<String?>(nil)
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        keyType.withLockedValue { $0 = HostKeyInfo(hostKey: hostKey)?.keyType }
        validationCompletePromise.succeed(())
    }
}

/// A server trusted by one key that later gains a key of another type must keep presenting the trusted one, or
/// the app reports a changed host key although nothing changed.
struct HostKeyPreferenceTests {
    @Test(arguments: [
        (["ecdsa-sha2-nistp256"], "ecdsa-sha2-nistp256"),
        (["ssh-ed25519"], "ssh-ed25519"),
        ([], "ssh-ed25519"),
        // The server has no such key any more: the usual order decides, and the trust check sees the difference.
        (["ecdsa-sha2-nistp521"], "ssh-ed25519"),
    ] as [([String], String)])
    func serverPresentsTheTrustedKeyType(preferred: [String], expected: String) throws {
        let recorder = RecordingHostKey()
        var clientConfiguration = SSHClientConfiguration(
            userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: recorder)
        clientConfiguration.preferredHostKeyAlgorithms = preferred
        let serverConfiguration = SSHServerConfiguration(
            hostKeys: [
                NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()),
                NIOSSHPrivateKey(p256Key: P256.Signing.PrivateKey()),
            ],
            userAuthDelegate: SignInFailureTests.RejectingServer(acceptsPasswords: true))
        let client = EmbeddedChannel()
        let server = EmbeddedChannel()
        try client.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .client(clientConfiguration), allocator: client.allocator, inboundChildChannelInitializer: nil))
        try server.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .server(serverConfiguration), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try client.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        try server.connect(to: SocketAddress(ipAddress: "192.0.2.2", port: 22)).wait()
        for _ in 0..<100 where recorder.keyType.withLockedValue({ $0 }) == nil {
            client.embeddedEventLoop.run()
            server.embeddedEventLoop.run()
            while case .byteBuffer(let packet)? = try client.readOutbound(as: IOData.self) {
                try server.writeInbound(packet)
            }
            while case .byteBuffer(let packet)? = try server.readOutbound(as: IOData.self) {
                try client.writeInbound(packet)
            }
        }
        #expect(recorder.keyType.withLockedValue { $0 } == expected)
        _ = try? client.finish()
        _ = try? server.finish()
    }

    /// Sign-in with an RSA key never offers a SHA-1 signature, and the key itself is encoded as ssh-rsa whatever
    /// signs with it (RFC 8332): servers that read the encoded name refuse any other.
    @Test
    func rsaKeyIsOfferedWithSHA2Only() throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048"]))
        let offers = try SSHKeyMaterialParser.parseKeyVariants(key.privateKey, passphrase: nil)
            .map { openSSHLine($0).split(separator: " ").map(String.init) }
        #expect(offers.map { $0[0] } == ["rsa-sha2-512", "rsa-sha2-256"])
        let encoded = try #require(key.publicKeyLine.split(separator: " ").last.map(String.init))
        #expect(offers.map { $0[1] } == [encoded, encoded])
    }
}
