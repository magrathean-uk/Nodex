import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// The start of a connection as it goes over the wire: what the app offers, how the server proves its host key,
/// and what still goes out when that key is refused. The real client and server handlers exchange packets in memory.
struct HostKeyExchangeTests {
    /// The names in the app's first key exchange message. A new cipher, MAC or host key algorithm has to be added here
    /// on purpose. The key exchange itself is in HybridNegotiationTests.
    @Test
    func clientOffersTheseAlgorithmsOnly() throws {
        let wire = try Wire(hostKeys: [NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())], trust: .accepts)
        wire.run()
        let offer = try #require(wire.clientOffer)
        #expect(
            offer.hostKeys == [
                "ssh-ed25519", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp521",
                "rsa-sha2-512", "rsa-sha2-256", "ssh-rsa",
            ])
        let ciphers = ["aes256-gcm@openssh.com", "aes128-gcm@openssh.com", "aes256-ctr", "aes128-ctr"]
        #expect(offer.ciphersToServer == ciphers)
        #expect(offer.ciphersToClient == ciphers)
        let macs = ["hmac-sha2-256-etm@openssh.com", "hmac-sha2-512-etm@openssh.com"]
        #expect(offer.macsToServer == macs)
        #expect(offer.macsToClient == macs)
        wire.close()
    }

    enum RSAServer: CaseIterable, Sendable { case sha512Only, sha256Only, sha1Only, everyAlgorithm }

    /// An RSA host key is the same ssh-rsa key whatever signs with it (RFC 8332), and SHA-1 is used only when the
    /// server knows nothing else.
    @Test(arguments: RSAServer.allCases)
    func rsaHostKeyIsProvedWithTheBestAlgorithmOfTheServer(_ server: RSAServer) throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048"]))
        let sha2 = try SSHKeyMaterialParser.parseKeyVariants(key.privateKey, passphrase: nil)
        let sha1 = try OpenSSHPrivateKeyParser.parse(key.privateKey, passphrase: nil)
        try #require(sha2.map(\.publicKey.algorithmName) == ["rsa-sha2-512", "rsa-sha2-256"])
        try #require(sha1.publicKey.algorithmName == "ssh-rsa")

        let hostKeys: [NIOSSHPrivateKey]
        let expected: String
        switch server {
        case .sha512Only: (hostKeys, expected) = ([sha2[0]], "rsa-sha2-512")
        case .sha256Only: (hostKeys, expected) = ([sha2[1]], "rsa-sha2-256")
        case .sha1Only: (hostKeys, expected) = ([sha1], "ssh-rsa")
        case .everyAlgorithm: (hostKeys, expected) = ([sha1] + sha2, "rsa-sha2-512")
        }
        let wire = try Wire(hostKeys: hostKeys, trust: .accepts)
        wire.run()

        #expect(wire.hostKeySignature == expected)
        // The trust store knows the key by the fingerprint and the type that ssh-keygen prints.
        let presented = try #require(wire.hostKeys.presented)
        #expect(presented.keyType == "ssh-rsa")
        #expect(presented.fingerprint == normalizeSSHFingerprint(key.fingerprint))
        #expect(wire.clientSentNewKeys)
        #expect(wire.credentials.requests > 0)
        wire.close()
    }

    /// The password of a refused server's user stays here: no new keys, so no encryption and no sign-in.
    @Test(arguments: [HostKeyAnswer.Kind.refuses, .refusesLater])
    func refusedHostKeyEndsTheConnectionBeforeSignIn(_ trust: HostKeyAnswer.Kind) throws {
        let wire = try Wire(hostKeys: [NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())], trust: trust)
        wire.run()
        #expect(wire.hostKeys.presented != nil)
        if trust == .refusesLater {
            // While the user is still being asked, nothing may go out either.
            #expect(wire.client.isActive)
            #expect(!wire.clientSentNewKeys)
            #expect(wire.credentials.requests == 0)
            wire.hostKeys.refuseNow()
            wire.run()
        }
        #expect(!wire.clientSentNewKeys)
        #expect(wire.credentials.requests == 0)
        #expect(!wire.client.isActive)
        wire.close()
    }

    /// The same exchange with an accepted key, so that the checks above cannot pass because nothing happened.
    @Test
    func acceptedHostKeyLeadsToSignIn() throws {
        let wire = try Wire(hostKeys: [NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())], trust: .accepts)
        wire.run()
        #expect(wire.clientSentNewKeys)
        #expect(wire.credentials.requests > 0)
        wire.close()
    }
}

/// Stands in for the trust check.
final class HostKeyAnswer: NIOSSHClientServerAuthenticationDelegate, Sendable {
    enum Kind: Sendable { case accepts, refuses, refusesLater }

    private let kind: Kind
    private let state = NIOLockedValueBox<(presented: HostKeyInfo?, waiting: EventLoopPromise<Void>?)>((nil, nil))

    init(_ kind: Kind) { self.kind = kind }

    var presented: HostKeyInfo? { state.withLockedValue { $0.presented } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let info = HostKeyInfo(hostKey: hostKey)
        state.withLockedValue { $0.presented = info }
        switch kind {
        case .accepts: validationCompletePromise.succeed(())
        case .refuses: validationCompletePromise.fail(SSHError.hostKeyNotTrusted(host: "host.example"))
        case .refusesLater: state.withLockedValue { $0.waiting = validationCompletePromise }
        }
    }

    func refuseNow() {
        let waiting = state.withLockedValue { state -> EventLoopPromise<Void>? in
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.fail(SSHError.hostKeyNotTrusted(host: "host.example"))
    }
}

/// Counts how often sign-in asks for a credential, and has none.
final class CountingCredentials: NIOSSHClientUserAuthenticationDelegate, Sendable {
    private let count = NIOLockedValueBox(0)

    var requests: Int { count.withLockedValue { $0 } }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        count.withLockedValue { $0 += 1 }
        nextChallengePromise.succeed(nil)
    }
}

/// A client and a server handler joined in memory, with a reader on the packets that are not encrypted yet.
private final class Wire {
    struct Offer {
        let hostKeys, ciphersToServer, ciphersToClient, macsToServer, macsToClient: [String]
    }

    let client = EmbeddedChannel()
    let hostKeys: HostKeyAnswer
    let credentials = CountingCredentials()
    private(set) var clientOffer: Offer?
    private(set) var clientSentNewKeys = false
    /// The algorithm name in the signature that proves the host key.
    private(set) var hostKeySignature: String?
    private let server = EmbeddedChannel()
    private var serverSentNewKeys = false

    init(hostKeys keys: [NIOSSHPrivateKey], trust: HostKeyAnswer.Kind) throws {
        RSAKeySupport.registerAlgorithms()
        hostKeys = HostKeyAnswer(trust)
        let clientConfiguration = SSHClientConfiguration(userAuthDelegate: credentials, serverAuthDelegate: hostKeys)
        let serverConfiguration = SSHServerConfiguration(
            hostKeys: keys, userAuthDelegate: SignInFailureTests.RejectingServer(acceptsPasswords: true))
        try client.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .client(clientConfiguration), allocator: client.allocator, inboundChildChannelInitializer: nil))
        try server.pipeline.syncOperations.addHandler(
            NIOSSHHandler(role: .server(serverConfiguration), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try client.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        try server.connect(to: SocketAddress(ipAddress: "192.0.2.2", port: 22)).wait()
    }

    /// Passes packets on until neither side has any left. A side that closes reports it as an error on the way,
    /// which the tests read from the state they check.
    func run() {
        var moved = true
        while moved {
            moved = false
            client.embeddedEventLoop.run()
            server.embeddedEventLoop.run()
            while case .byteBuffer(let bytes)? = try? client.readOutbound(as: IOData.self) {
                readClient(bytes)
                _ = try? server.writeInbound(bytes)
                moved = true
            }
            while case .byteBuffer(let bytes)? = try? server.readOutbound(as: IOData.self) {
                readServer(bytes)
                _ = try? client.writeInbound(bytes)
                moved = true
            }
        }
    }

    func close() {
        _ = try? client.finish()
        _ = try? server.finish()
    }

    private func readClient(_ bytes: ByteBuffer) {
        guard !clientSentNewKeys else { return }
        for message in Self.messages(in: bytes) {
            switch message.type {
            case 20: clientOffer = Self.offer(in: message.body)
            case 21: clientSentNewKeys = true
            default: break
            }
        }
    }

    private func readServer(_ bytes: ByteBuffer) {
        guard !serverSentNewKeys else { return }
        for message in Self.messages(in: bytes) {
            switch message.type {
            case 21:
                serverSentNewKeys = true
            case 31:
                // The host key, the server's part of the exchange and the signature, which starts with its name.
                var body = message.body
                guard Self.readString(&body) != nil, Self.readString(&body) != nil,
                    var signature = Self.readString(&body), let name = Self.readString(&signature)
                else { continue }
                hostKeySignature = String(buffer: name)
            default:
                break
            }
        }
    }

    /// The messages of cleartext packets, up to the one after which everything is encrypted.
    private static func messages(in bytes: ByteBuffer) -> [(type: UInt8, body: ByteBuffer)] {
        // The version line is no packet.
        guard !bytes.readableBytesView.starts(with: "SSH-".utf8) else { return [] }
        var bytes = bytes
        var messages: [(type: UInt8, body: ByteBuffer)] = []
        while var packet = readString(&bytes) {
            guard packet.readInteger(as: UInt8.self) != nil, let type = packet.readInteger(as: UInt8.self) else { break }
            messages.append((type, packet))
            if type == 21 { break }
        }
        return messages
    }

    private static func offer(in body: ByteBuffer) -> Offer? {
        var body = body
        guard body.readSlice(length: 16) != nil else { return nil }  // the cookie
        var lists: [[String]] = []
        for _ in 0..<6 {
            guard let list = readString(&body) else { return nil }
            lists.append(String(buffer: list).split(separator: ",").map(String.init))
        }
        // The first list names the key exchanges.
        return Offer(
            hostKeys: lists[1], ciphersToServer: lists[2], ciphersToClient: lists[3],
            macsToServer: lists[4], macsToClient: lists[5])
    }

    /// A length and that many bytes: the form of a string, and of a packet too.
    private static func readString(_ bytes: inout ByteBuffer) -> ByteBuffer? {
        guard let length = bytes.readInteger(as: UInt32.self) else { return nil }
        return bytes.readSlice(length: Int(length))
    }
}
