//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2019 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Nodex, 2026: bounds the version line, the lines before it and the encrypted packet length, and returns the version line only.

import NIOCore

struct SSHPacketParser {
    enum State {
        case initialized
        case cleartextWaitingForLength
        case cleartextWaitingForBytes(UInt32)
        case encryptedWaitingForLength(NIOSSHTransportProtection)
        case encryptedWaitingForBytes(UInt32, NIOSSHTransportProtection)
    }

    /// RFC 4253 § 4.2 limits the version line to 255 bytes, including CR and LF.
    internal static let maximumVersionStringLength = 255

    /// The longest line a client accepts before the version line, matching OpenSSH.
    internal static let maximumBannerLineLength = 8192

    /// The number of lines a client accepts before the version line, matching OpenSSH.
    internal static let maximumPreambleLineCount = 1024

    /// Room for the framing and padding (RFC 4253 § 6) around a payload of the maximum packet size.
    private static let packetFramingHeadroom = 1024

    private let isServer: Bool
    private var preambleLineCount = 0
    private var buffer: ByteBuffer
    private var state: State
    private var sequenceNumber: UInt32 = 0
    private let maximumPacketSize: Int
    internal static let defaultMaximumPacketSize = 1 << 17

    /// Testing only: the number of bytes we can discard from this buffer.
    internal var _discardableBytes: Int {
        self.buffer.readerIndex
    }

    init(isServer: Bool, allocator: ByteBufferAllocator, maximumPacketSize: Int = defaultMaximumPacketSize) {
        // Assert that users don't provide a packet size lower than allowed by spec
        precondition(maximumPacketSize >= 32768, "Maximum Packet Size is below minimum requirement as specified by RFC 4254")
        precondition(maximumPacketSize <= (1 << 24), "Maximum Packet Size is set abnormally high")

        self.isServer = isServer
        self.buffer = allocator.buffer(capacity: 0)
        self.state = .initialized
        self.maximumPacketSize = maximumPacketSize
    }

    mutating func append(bytes: inout ByteBuffer) {
        self.buffer.writeBuffer(&bytes)
    }

    /// Encryption schemes can be added to a packet parser whenever encryption is negotiated.
    /// They must be added monotonically, and may only be added once, while the parser is in an
    /// idle state.
    mutating func addEncryption(_ protection: NIOSSHTransportProtection) {
        switch self.state {
        case .cleartextWaitingForLength:
            self.state = .encryptedWaitingForLength(protection)
        case .encryptedWaitingForLength:
            self.state = .encryptedWaitingForLength(protection)
        case .cleartextWaitingForBytes, .initialized, .encryptedWaitingForBytes:
            preconditionFailure("Adding encryption in invalid state: \(self.state)")
        }
    }

    mutating func nextPacket() throws -> SSHMessage? {
        // This parser has a slightly strange strategy: we leave the packet length field in the buffer until we're done.
        // This is necessary because some transport protection schemes need the length field for MACing purposes, and can
        // benefit from us maintaining the state instead of having to do it themselves.
        defer {
            self.reclaimBytes()
        }

        switch self.state {
        case .initialized:
            if let version = try self.readVersion() {
                self.state = .cleartextWaitingForLength
                return .version(version)
            }
            return nil
        case .cleartextWaitingForLength:
            if let length = self.buffer.getInteger(at: self.buffer.readerIndex, as: UInt32.self) {
                if length >= self.maximumPacketSize {
                    throw NIOSSHError.invalidEncryptedPacketLength
                }

                if let message = try self.parsePlaintext(length: length) {
                    self.state = .cleartextWaitingForLength
                    self.sequenceNumber = self.sequenceNumber &+ 1
                    return message
                }
                self.state = .cleartextWaitingForBytes(length)
                return nil
            }
            return nil
        case .cleartextWaitingForBytes(let length):
            if let message = try self.parsePlaintext(length: length) {
                self.state = .cleartextWaitingForLength
                self.sequenceNumber = self.sequenceNumber &+ 1
                return message
            }
            return nil
        case .encryptedWaitingForLength(let protection):
            guard let length = try self.decryptLength(protection: protection) else {
                return nil
            }

            if let message = try self.parseCiphertext(length: length, protection: protection) {
                self.state = .encryptedWaitingForLength(protection)
                self.sequenceNumber = self.sequenceNumber &+ 1
                return message
            }
            self.state = .encryptedWaitingForBytes(length, protection)
            return nil
        case .encryptedWaitingForBytes(let length, let protection):
            if let message = try self.parseCiphertext(length: length, protection: protection) {
                self.state = .encryptedWaitingForLength(protection)
                self.sequenceNumber = self.sequenceNumber &+ 1
                return message
            }
            return nil
        }
    }

    private mutating func reclaimBytes() {
        if self.buffer.readerIndex > 1024, self.buffer.readerIndex > (self.buffer.readableBytes / 2) {
            self.buffer.discardReadBytes()
        }
    }

    /// Lines before the version line are discarded: only the identification string belongs in the exchange hash.
    private mutating func readVersion() throws -> String? {
        let carriageReturn = UInt8(ascii: "\r")
        let lineFeed = UInt8(ascii: "\n")

        while true {
            let slice = self.buffer.readableBytesView
            // Per RFC 4253 § 4.2 only a server may send other lines first, so a client's first line must be its version.
            let isVersion = self.isServer || slice.starts(with: "SSH-".utf8)
            let maximumLength = isVersion ? Self.maximumVersionStringLength : Self.maximumBannerLineLength

            guard let lineFeedIndex = slice.firstIndex(of: lineFeed) else {
                // Don't buffer without limit for a peer that never ends its line.
                if slice.count > maximumLength {
                    throw NIOSSHError.excessiveVersionLength
                }
                return nil
            }

            let line = slice[slice.startIndex ..< lineFeedIndex]
            if line.count + 1 > maximumLength {
                throw NIOSSHError.excessiveVersionLength
            }
            self.buffer.moveReaderIndex(forwardBy: line.count + 1)

            if isVersion {
                return String(decoding: line.last == carriageReturn ? line.dropLast() : line, as: UTF8.self)
            }

            self.preambleLineCount += 1
            if self.preambleLineCount > Self.maximumPreambleLineCount {
                throw NIOSSHError.excessiveVersionLength
            }
        }
    }

    private mutating func decryptLength(protection: NIOSSHTransportProtection) throws -> UInt32? {
        let blockSize = protection.cipherBlockSize
        guard self.buffer.readableBytes >= blockSize else {
            return nil
        }

        try protection.decryptFirstBlock(&self.buffer)

        // This force unwrap is safe because we must have a block size, and a block size is always going to be more than 4 bytes.
        let packetLength = self.buffer.getInteger(at: self.buffer.readerIndex, as: UInt32.self)!

        // The length is not authenticated yet, so check it before adding to it: the sum could overflow.
        guard packetLength <= self.maximumPacketSize + Self.packetFramingHeadroom else {
            throw NIOSSHError.invalidEncryptedPacketLength
        }

        return packetLength + UInt32(protection.macBytes)
    }

    private mutating func parsePlaintext(length: UInt32) throws -> SSHMessage? {
        try self.buffer.rewindReaderOnError { buffer in
            guard var buffer = buffer.readSlice(length: Int(length) + MemoryLayout<UInt32>.size) else {
                return nil
            }

            // We have enough length. Skip over the frame length now.
            buffer.moveReaderIndex(forwardBy: MemoryLayout<UInt32>.size)

            var content = try buffer.sliceContentFromPadding()
            guard let message = try content.readSSHMessage(), content.readableBytes == 0, buffer.readableBytes == 0 else {
                // Throw this error if the content wasn't exactly the right length for the message.
                throw NIOSSHError.invalidPacketFormat
            }

            return message
        }
    }

    private mutating func parseCiphertext(length: UInt32, protection: NIOSSHTransportProtection) throws -> SSHMessage? {
        try self.buffer.rewindReaderOnError { buffer in
            guard var buffer = buffer.readSlice(length: Int(length) + MemoryLayout<UInt32>.size) else {
                return nil
            }

            var content = try protection.decryptAndVerifyRemainingPacket(&buffer, sequenceNumber: sequenceNumber)
            guard let message = try content.readSSHMessage(), content.readableBytes == 0, buffer.readableBytes == 0 else {
                // Throw this error if the content wasn't exactly the right length for the message.
                throw NIOSSHError.invalidPacketFormat
            }

            return message
        }
    }
}

private extension ByteBuffer {
    /// Given a ByteBuffer that is exactly the size of a packet with padding (i.e. the padding byte is first),
    /// slices out the part of the packet that is content and returns it, while moving the reader index over the entire
    /// packet.
    mutating func sliceContentFromPadding() throws -> ByteBuffer {
        guard let paddingLength = self.readInteger(as: UInt8.self) else {
            throw NIOSSHError.insufficientPadding
        }

        guard let contentSlice = self.readSlice(length: self.readableBytes - Int(paddingLength)) else {
            throw NIOSSHError.excessPadding
        }

        guard self.readerIndex + Int(paddingLength) == self.writerIndex else {
            throw NIOSSHError.invalidPacketFormat
        }

        self.moveReaderIndex(forwardBy: Int(paddingLength))

        return contentSlice
    }
}
