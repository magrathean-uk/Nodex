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
        // A trusted RSA key is saved as ssh-rsa, whichever algorithm it signs with.
        (["ssh-rsa"], "ssh-rsa"),
    ] as [([String], String)])
    func serverPresentsTheTrustedKeyType(preferred: [String], expected: String) throws {
        RSAKeySupport.registerAlgorithms()
        let rsaKey = try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048"]))
        let recorder = RecordingHostKey()
        var clientConfiguration = SSHClientConfiguration(
            userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: recorder)
        clientConfiguration.preferredHostKeyAlgorithms = preferred
        let serverConfiguration = try SSHServerConfiguration(
            hostKeys: [
                NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()),
                NIOSSHPrivateKey(p256Key: P256.Signing.PrivateKey()),
            ] + SSHKeyMaterialParser.parseKeyVariants(rsaKey.privateKey, passphrase: nil),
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
        #expect(key.publicKeyLine.hasPrefix("ssh-rsa "))
        let offers = try SSHKeyMaterialParser.parseKeyVariants(key.privateKey, passphrase: nil)
        #expect(offers.map(\.publicKey.algorithmName) == ["rsa-sha2-512", "rsa-sha2-256"])
        #expect(offers.map(openSSHLine) == [key.publicKeyLine, key.publicKeyLine])
        // The line the key library copies for authorized_keys, which knows no other type name for an RSA key.
        #expect(try SSHKeyMaterialParser.details(key.privateKey, passphrase: nil).publicKey == key.publicKeyLine)
    }
}
