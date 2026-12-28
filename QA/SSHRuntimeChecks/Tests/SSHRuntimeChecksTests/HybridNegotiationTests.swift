#if canImport(CryptoKit) && compiler(>=6.2)
import Crypto
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing

struct DenyHybridAuth: NIOSSHServerUserAuthenticationDelegate {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .all }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) { responsePromise.succeed(.failure) }
}

/// Accepts every sign-in and remembers that one was asked for.
struct AcceptAndRecordHybridAuth: NIOSSHServerUserAuthenticationDelegate {
    let wasAsked = NIOLockedValueBox(false)
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .all }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        wasAsked.withLockedValue { $0 = true }
        responsePromise.succeed(.success)
    }
}

/// The hybrid exchange needs macOS 26. The package runs from macOS 15, where `@available` makes a test count as
/// skipped; a guard that returns would count it as passed.
struct HybridNegotiationTests {
    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, *)
    @Test func explicitExchangePreservesSessionAndDirectionalKeys() throws {
        let allocator = ByteBufferAllocator()
        let host = NIOSSHPrivateKey(ed25519Key: .init())
        let clientConfig = SSHClientConfiguration(userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: AcceptAnyHostKey())
        let serverConfig = SSHServerConfiguration(hostKeys: [host], userAuthDelegate: DenyHybridAuth())
        let session = allocator.buffer(bytes: [UInt8](repeating: 42, count: 32))
        var client = try NIOSSHMLKEM768X25519(ourRole: .client(clientConfig), previousSessionIdentifier: session)
        var server = try NIOSSHMLKEM768X25519(ourRole: .server(serverConfig), previousSessionIdentifier: session)
        let sizes = ExpectedKeySizes(ivSize: 16, encryptionKeySize: 32, macKeySize: 64)
        var clientTranscript = allocator.buffer(string: "exchange transcript")
        var serverTranscript = clientTranscript
        let (serverResult, reply) = try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: client.initiateKeyExchangeClientSide(allocator: allocator), serverHostKey: host, initialExchangeBytes: &serverTranscript, allocator: allocator, expectedKeySizes: sizes)
        let clientResult = try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: reply, initialExchangeBytes: &clientTranscript, allocator: allocator, expectedKeySizes: sizes)
        #expect(clientResult.sessionID == session)
        #expect(serverResult.sessionID == session)
        #expect(clientResult.keys.outboundEncryptionKey == serverResult.keys.inboundEncryptionKey)
        #expect(clientResult.keys.inboundMACKey == serverResult.keys.outboundMACKey)
        #expect(clientResult.keys.inboundMACKey.bitCount == 512)
    }
    /// Runs on until the server reads the client's sign-in request. That request is encrypted, so both sides have
    /// exchanged NEWKEYS and derived the same keys; the two exchange messages alone would not show it.
    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, *)
    @Test func explicitHybridNegotiatesThroughHandlers() throws {
        var cc = SSHClientConfiguration(userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: AcceptAnyHostKey())
        let host = NIOSSHPrivateKey(ed25519Key: .init())
        let signIn = AcceptAndRecordHybridAuth()
        var sc = SSHServerConfiguration(hostKeys: [host], userAuthDelegate: signIn)
        cc.keyExchangeAlgorithms = [NIOSSHMLKEM768X25519.self]
        sc.keyExchangeAlgorithms = [NIOSSHMLKEM768X25519.self]
        let client = EmbeddedChannel()
        let server = EmbeddedChannel()
        try client.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .client(cc), allocator: client.allocator, inboundChildChannelInitializer: nil))
        try server.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .server(sc), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try client.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22001)).wait()
        try server.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22002)).wait()
        var sawHybridInit = false
        var sawHybridReply = false
        for _ in 0..<100 {
            client.embeddedEventLoop.run()
            server.embeddedEventLoop.run()
            while let data = try client.readOutbound(as: IOData.self) {
                guard case .byteBuffer(let packet) = data else { continue }
                if packet.getInteger(at: packet.readerIndex + 5, as: UInt8.self) == 30 { sawHybridInit = true }
                _ = try server.writeInbound(packet)
            }
            while let data = try server.readOutbound(as: IOData.self) {
                guard case .byteBuffer(let packet) = data else { continue }
                if packet.getInteger(at: packet.readerIndex + 5, as: UInt8.self) == 31 { sawHybridReply = true }
                _ = try client.writeInbound(packet)
            }
            if signIn.wasAsked.withLockedValue({ $0 }) { break }
        }
        #expect(sawHybridInit && sawHybridReply)
        #expect(signIn.wasAsked.withLockedValue { $0 }, "no encrypted sign-in request reached the server")
        _ = try? client.finish()
        _ = try? server.finish()
    }

    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, *)
    @Test func invalidHybridInputDisconnectsWithoutNewKeys() throws {
        var cc = SSHClientConfiguration(userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: AcceptAnyHostKey())
        let host = NIOSSHPrivateKey(ed25519Key: .init())
        var sc = SSHServerConfiguration(hostKeys: [host], userAuthDelegate: DenyHybridAuth())
        cc.keyExchangeAlgorithms = [NIOSSHMLKEM768X25519.self]
        sc.keyExchangeAlgorithms = [NIOSSHMLKEM768X25519.self]
        let client = EmbeddedChannel()
        let server = EmbeddedChannel()
        try client.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .client(cc), allocator: client.allocator, inboundChildChannelInitializer: nil))
        try server.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .server(sc), allocator: server.allocator, inboundChildChannelInitializer: nil))
        try client.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22001)).wait()
        try server.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22002)).wait()
        var injected = false
        for _ in 0..<100 where !injected {
            client.embeddedEventLoop.run(); server.embeddedEventLoop.run()
            while let data = try client.readOutbound(as: IOData.self) {
                guard case .byteBuffer(var packet) = data else { continue }
                if packet.getInteger(at: packet.readerIndex + 5, as: UInt8.self) == 30 {
                    #expect(packet.getInteger(at: packet.readerIndex + 6, as: UInt32.self) == 1216)
                    packet.setBytes([UInt8](repeating: 0, count: 32), at: packet.readerIndex + 10 + 1184)
                    #expect(throws: (any Error).self) { try server.writeInbound(packet) }
                    injected = true
                    break
                }
                _ = try server.writeInbound(packet)
            }
            if !injected {
                while let data = try server.readOutbound(as: IOData.self) {
                    guard case .byteBuffer(let packet) = data else { continue }
                    _ = try client.writeInbound(packet)
                }
            }
        }
        #expect(injected)
        server.embeddedEventLoop.run()
        #expect(!server.isActive)
        let nextPacket = try server.readOutbound(as: IOData.self)
        let outbound = try #require(nextPacket)
        guard case .byteBuffer(let packet) = outbound else { Issue.record("Expected disconnect packet"); return }
        #expect(packet.getInteger(at: packet.readerIndex + 5, as: UInt8.self) == 1)
        #expect(packet.getInteger(at: packet.readerIndex + 6, as: UInt32.self) == 3)
        #expect(try server.readOutbound(as: IOData.self) == nil)
        _ = try? client.finish(); _ = try? server.finish()
    }

    @Test func defaultPreferenceRetainsClassicalOrder() {
        let config = SSHClientConfiguration(userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: AcceptAnyHostKey())
        let names = config.keyExchangeAlgorithms.flatMap { $0.keyExchangeAlgorithmNames.map(String.init) }
        let classical = ["ecdh-sha2-nistp384", "ecdh-sha2-nistp256", "ecdh-sha2-nistp521", "curve25519-sha256", "curve25519-sha256@libssh.org"]
        if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, *) {
            #expect(names == ["mlkem768x25519-sha256"] + classical)
        } else {
            #expect(names == classical)
        }
    }

}
#endif
