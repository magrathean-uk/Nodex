//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2019-2023 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Nodex, 2026: new tests; the channel tests follow Apple's ChildChannelMultiplexerTests.

import NIOCore
import NIOEmbedded
import XCTest

@testable import NIOSSH

/// What a server sends must end in an error or in normal service, never in a trap or an endless loop.
final class PeerInputHandlingTests: XCTestCase {
    private func assertThrows<T>(_ type: NIOSSHError.ErrorType, line: UInt = #line, _ body: () throws -> T) {
        XCTAssertThrowsError(try body(), line: line) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, type, line: line)
        }
    }

    // MARK: Closing a channel while output still arrives

    /// A window adjust is due once less than half of the window is left.
    private static let moreThanHalfTheWindow =
        Constants.defaultMaximumChannelPacketSize * Constants.channelWindowSizePacketMultiple / 2 + 1

    func testWindowAdjustOnAnOpenChannel() throws {
        let harness = try ChannelHarness()
        defer { harness.finish() }
        _ = try harness.openChannel(autoRead: true)

        try harness.receiveData(count: Self.moreThanHalfTheWindow)
        harness.multiplexer.parentChannelReadComplete()

        XCTAssertEqual(harness.messageNames, ["open", "windowAdjust"])
    }

    func testNoWindowAdjustAfterLocalClose() throws {
        let harness = try ChannelHarness()
        defer { harness.finish() }
        let child = try harness.openChannel(autoRead: false)

        child.close(promise: nil)
        XCTAssertEqual(harness.messageNames, ["open", "close"])

        try harness.receiveData(count: Self.moreThanHalfTheWindow)
        child.read()

        XCTAssertEqual(harness.recorder.byteCount, Self.moreThanHalfTheWindow)
        XCTAssertEqual(harness.messageNames, ["open", "close"])
    }

    func testNoWindowAdjustWhenEOFArrivesWithTheData() throws {
        let harness = try ChannelHarness()
        defer { harness.finish() }
        _ = try harness.openChannel(autoRead: true)

        try harness.receiveData(count: Self.moreThanHalfTheWindow)
        try harness.multiplexer.receiveMessage(.channelEOF(.init(recipientChannel: 0)))
        harness.multiplexer.parentChannelReadComplete()

        XCTAssertEqual(harness.recorder.byteCount, Self.moreThanHalfTheWindow)
        XCTAssertEqual(harness.messageNames, ["open", "close"])
    }

    // MARK: Maximum packet size of zero

    func testOpenConfirmationWithZeroMaximumPacketSizeFailsTheChannel() throws {
        let harness = try ChannelHarness()
        defer { harness.finish() }

        let promise = harness.delegate.embedded.eventLoop.makePromise(of: Channel.self)
        harness.multiplexer.createChildChannel(promise, channelType: .session, nil)
        try harness.confirmChannel(maximumPacketSize: 0)

        self.assertThrows(.protocolViolation) { try promise.futureResult.wait() }
        XCTAssertEqual(harness.messageNames, ["open", "close"])
    }

    func testOpenRequestWithZeroMaximumPacketSizeIsRefused() throws {
        let harness = try ChannelHarness()
        defer { harness.finish() }

        let open = SSHMessage.ChannelOpenMessage(type: .session, senderChannel: 1, initialWindowSize: 1 << 20, maximumPacketSize: 0)
        try harness.multiplexer.receiveMessage(.channelOpen(open))

        XCTAssertEqual(harness.messageNames, ["openFailure"])
    }

    // MARK: Encrypted packet length

    func testEncryptedLengthIsCheckedBeforeTheMACSizeIsAdded() throws {
        let tooLong: [UInt32] = [.max, .max - 15, (1 << 17) + 1025]
        for length in tooLong {
            var parser = try self.encryptedParser()
            self.assertThrows(.protocolViolation) { try self.parseLength(length, with: &parser) }
        }

        // A payload of the maximum packet size plus its framing is allowed, so the parser waits for the rest.
        var parser = try self.encryptedParser()
        XCTAssertNil(try self.parseLength((1 << 17) + 1024, with: &parser))
    }

    private func encryptedParser() throws -> SSHPacketParser {
        var parser = SSHPacketParser(isServer: false, allocator: ByteBufferAllocator())
        XCTAssertEqual(try self.parseVersion("SSH-2.0-Example_1.0\r\n", with: &parser), "SSH-2.0-Example_1.0")
        parser.addEncryption(ProtectionWithMAC())
        return parser
    }

    private func parseLength(_ length: UInt32, with parser: inout SSHPacketParser) throws -> SSHMessage? {
        var bytes = ByteBuffer()
        bytes.writeInteger(length)
        bytes.writeRepeatingByte(0, count: 12)
        parser.append(bytes: &bytes)
        return try parser.nextPacket()
    }

    // MARK: Version line

    func testLinesBeforeTheVersionAreNotPartOfIt() throws {
        var parser = SSHPacketParser(isServer: false, allocator: ByteBufferAllocator())

        XCTAssertNil(try self.parseVersion("Use of this host is logged.\r\nSecond line\nSSH", with: &parser))
        XCTAssertEqual(
            try self.parseVersion("-2.0-Example_1.0 comment\r\n", with: &parser),
            "SSH-2.0-Example_1.0 comment"
        )
    }

    func testVersionExchangeIsBounded() throws {
        let version = "SSH-2.0-Example_1.0\r\n"
        let lines = String(repeating: "line\n", count: SSHPacketParser.maximumPreambleLineCount)

        var parser = SSHPacketParser(isServer: false, allocator: ByteBufferAllocator())
        XCTAssertEqual(try self.parseVersion(lines + version, with: &parser), "SSH-2.0-Example_1.0")

        let tooLong = [
            "line\n" + lines + version,
            "SSH-2.0-" + String(repeating: "x", count: 247) + "\n",
            "SSH-2.0-" + String(repeating: "x", count: 248),
            String(repeating: "x", count: SSHPacketParser.maximumBannerLineLength + 1),
        ]
        for text in tooLong {
            var parser = SSHPacketParser(isServer: false, allocator: ByteBufferAllocator())
            self.assertThrows(.protocolViolation) { try self.parseVersion(text, with: &parser) }
        }
    }

    private func parseVersion(_ text: String, with parser: inout SSHPacketParser) throws -> String? {
        var bytes = ByteBuffer(string: text)
        parser.append(bytes: &bytes)
        guard case .some(.version(let version)) = try parser.nextPacket() else {
            return nil
        }
        return version
    }

    // MARK: Writing into a full buffer

    func testCompositeStringGrowsAFullBuffer() {
        var buffer = ByteBufferAllocator().buffer(capacity: 16)
        buffer.writeRepeatingByte(0xFF, count: buffer.capacity)
        XCTAssertEqual(buffer.writableBytes, 0)
        let prefix = buffer.readableBytes

        buffer.writeCompositeSSHString { $0.writeInteger(UInt64(9)) }

        buffer.moveReaderIndex(forwardBy: prefix)
        XCTAssertEqual(Array(buffer.readableBytesView), [0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 9])
    }

    func testCleartextPacketGrowsAnEmptyBuffer() throws {
        var serializer = SSHPacketSerializer()
        var version = ByteBuffer()
        try serializer.serialize(message: .version("SSH-2.0-Example_1.0"), to: &version)

        var buffer = ByteBuffer()
        try serializer.serialize(message: .newKeys, to: &buffer)

        // The length field, then the padding length: one byte of payload and ten of padding.
        XCTAssertEqual(buffer.readableBytes, 16)
        XCTAssertEqual(buffer.readBytes(length: 5), [0, 0, 0, 12, 10])
    }

    // MARK: MAC negotiation

    private static let etmOnly: [Substring] = ["hmac-sha2-512-etm@openssh.com", "hmac-sha2-256-etm@openssh.com"]

    func testAEADCipherNeedsNoCommonMAC() throws {
        for peerMACs in [Self.etmOnly, ["hmac-sha2-256", "hmac-sha2-512"], ["umac-128@openssh.com"]] {
            let reply = try self.negotiate(
                SSHConnectionStateMachine.bundledTransportProtectionSchemes,
                peerCiphers: ["aes256-gcm@openssh.com"],
                peerMACs: peerMACs
            )
            guard case .some(.keyExchangeInit) = reply?.first else {
                return XCTFail("Unexpected reply: \(String(describing: reply))")
            }
        }
    }

    func testServerWithoutGCMGetsCounterModeWithAnEncryptThenMACName() throws {
        let schemes = SSHConnectionStateMachine.bundledTransportProtectionSchemes
        for cipher in ["aes256-ctr", "aes128-ctr"] as [Substring] {
            let ciphers: [Substring] = ["chacha20-poly1305@openssh.com", cipher]
            XCTAssertNotNil(try self.negotiate(schemes, peerCiphers: ciphers, peerMACs: Self.etmOnly))
            self.assertThrows(.keyExchangeNegotiationFailure) {
                try self.negotiate(schemes, peerCiphers: ciphers, peerMACs: ["hmac-sha2-256"])
            }
        }
    }

    func testOtherCiphersStillNeedACommonMAC() throws {
        self.assertThrows(.keyExchangeNegotiationFailure) {
            try self.negotiate([ProtectionWithMAC.self], peerCiphers: [Substring(ProtectionWithMAC.cipherName)], peerMACs: Self.etmOnly)
        }
        XCTAssertNotNil(
            try self.negotiate([ProtectionWithMAC.self], peerCiphers: [Substring(ProtectionWithMAC.cipherName)], peerMACs: ["hmac-sha2-256"])
        )
    }

    private func negotiate(
        _ schemes: [NIOSSHTransportProtection.Type],
        peerCiphers: [Substring],
        peerMACs: [Substring]
    ) throws -> SSHMultiMessage? {
        let configuration = SSHClientConfiguration(userAuthDelegate: NoCredentials(), serverAuthDelegate: NoTrust())
        var client = SSHKeyExchangeStateMachine(
            allocator: ByteBufferAllocator(),
            loop: EmbeddedEventLoop(),
            role: .client(configuration),
            remoteVersion: "SSH-2.0-Example_1.0",
            keyExchangeAlgorithms: configuration.keyExchangeAlgorithms,
            transportProtectionSchemes: schemes,
            previousSessionIdentifier: nil
        )
        let ours = client.createKeyExchangeMessage()
        client.send(keyExchange: ours)

        var theirs = ours
        theirs.encryptionAlgorithmsClientToServer = peerCiphers
        theirs.encryptionAlgorithmsServerToClient = peerCiphers
        theirs.macAlgorithmsClientToServer = peerMACs
        theirs.macAlgorithmsServerToClient = peerMACs
        return try client.handle(keyExchange: theirs)
    }
}

// MARK: - Helpers

/// One multiplexer on an embedded channel. Its first local channel has the ID 0 here and 1 at the peer.
private final class ChannelHarness {
    let delegate: RecordingDelegate
    let multiplexer: SSHChannelMultiplexer
    let recorder = ReadRecorder()

    init() throws {
        self.delegate = try RecordingDelegate()
        self.multiplexer = SSHChannelMultiplexer(
            delegate: self.delegate,
            allocator: ByteBufferAllocator(),
            childChannelInitializer: nil,
            maximumPacketSize: UInt32(Constants.defaultMaximumChannelPacketSize)
        )
    }

    func finish() {
        self.multiplexer.parentChannelInactive()
        self.multiplexer.parentHandlerRemoved()
        self.delegate.embedded.embeddedEventLoop.run()
    }

    func openChannel(autoRead: Bool) throws -> Channel {
        var child: Channel?
        self.multiplexer.createChildChannel(channelType: .session) { channel, _ in
            child = channel
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(self.recorder)
            }.flatMap {
                channel.setOption(ChannelOptions.autoRead, value: autoRead)
            }
        }
        try self.confirmChannel(maximumPacketSize: UInt32(Constants.defaultMaximumChannelPacketSize))
        return try XCTUnwrap(child)
    }

    func confirmChannel(maximumPacketSize: UInt32) throws {
        try self.multiplexer.receiveMessage(.channelOpenConfirmation(.init(
            recipientChannel: 0, senderChannel: 1, initialWindowSize: 1 << 24, maximumPacketSize: maximumPacketSize
        )))
    }

    func receiveData(count: Int) throws {
        try self.multiplexer.receiveMessage(.channelData(.init(recipientChannel: 0, data: ByteBuffer(repeating: 0, count: count))))
    }

    var messageNames: [String] {
        self.delegate.messages.map { message in
            switch message {
            case .channelOpen: return "open"
            case .channelOpenFailure: return "openFailure"
            case .channelClose: return "close"
            case .channelWindowAdjust: return "windowAdjust"
            default: return "other"
            }
        }
    }
}

private final class RecordingDelegate: SSHMultiplexerDelegate {
    let embedded = EmbeddedChannel()
    var messages: [SSHMessage] = []

    init() throws {
        // Child channels only activate on an active parent.
        try self.embedded.connect(to: SocketAddress(unixDomainSocketPath: "/fake")).wait()
    }

    var channel: Channel? { self.embedded }

    var username: String? { nil }

    func writeFromChildChannel(_ message: SSHMessage, _ promise: EventLoopPromise<Void>?) {
        self.messages.append(message)
        promise?.succeed(())
    }

    func flushFromChildChannel() {}
}

private final class ReadRecorder: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    var byteCount = 0

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        self.byteCount += self.unwrapInboundIn(data).data.readableBytes
    }
}

/// A scheme with a separate MAC, for the parser and the negotiation. It never handles a whole packet.
private final class ProtectionWithMAC: NIOSSHTransportProtection {
    static var cipherName: String { "cipher@example.com" }
    static var macNames: [String] { ["hmac-sha2-256"] }
    static var cipherBlockSize: Int { 16 }

    static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        ExpectedKeySizes(ivSize: 16, encryptionKeySize: 32, macKeySize: 32)
    }

    var macBytes: Int { 16 }

    init() {}

    init(initialKeys: NIOSSHSessionKeys, mac: String?) throws {}

    func updateKeys(_ newKeys: NIOSSHSessionKeys) throws {}

    func decryptFirstBlock(_ source: inout ByteBuffer) throws {}

    func decryptAndVerifyRemainingPacket(_ source: inout ByteBuffer, sequenceNumber: UInt32) throws -> ByteBuffer {
        throw NIOSSHError.invalidPacketFormat
    }

    func encryptPacket(_ packet: NIOSSHEncryptablePayload, to outboundBuffer: inout ByteBuffer, sequenceNumber: UInt32) throws {
        throw NIOSSHError.invalidPacketFormat
    }
}

private struct NoCredentials: NIOSSHClientUserAuthenticationDelegate {
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        nextChallengePromise.succeed(nil)
    }
}

private struct NoTrust: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.fail(NIOSSHError.invalidPacketFormat)
    }
}
