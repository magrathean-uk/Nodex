// Fuzz target: Nodex SSH agent protocol (Nodex/Services/SSH/Agent): AgentServerHandler (framing, message dispatch,
// the session-bind@openssh.com extension with its host key and signature parsers for ed25519, ECDSA P-256/384/521
// and RSA) and AgentWireReader / AgentWireWriter.
//
// Input byte 0 selects the mode:
//   bit 7 clear  stream mode: the remaining bytes are fed to a fresh AgentServerHandler on an EmbeddedChannel,
//                whole when (b0 & 0x7f) == 0, otherwise in chunks of ((b0 & 0x7f) % 31) + 1 bytes;
//   bit 7 set    wire mode: byte 1 = op count n (max 64), then n op bytes (0 u32, 1 byte, 2 bool, 3 string), then data;
//                AgentWireReader is run against an array model; the writer round-trips the data.
//
// Caps: input 4 KiB. Requests 11 (list identities) and 13 (sign) start a Swift Task that writes to the channel from
// another thread, which an EmbeddedChannel cannot take, and need a real provider; the harness rewrites their message
// type to 0x63 (unknown, answered with failure) before feeding, so everything else in the dispatcher is covered.
// Oracles: exactly one well-formed reply (length prefix = payload length, type failure(5) or success(6)) per
// complete frame; the reply bytes do not depend on how the stream is chunked (checked unless some frame header
// announces more than the handler's 1 MiB cap, after which the handler discards its buffer by design).
import Crypto
import Foundation
import NIOCore
import NIOEmbedded
@testable import NodexSSH

private struct NoIdentities: AgentIdentityProvider {
    func listIdentities() async throws -> [AgentIdentity] { [] }
    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data { Data() }
}

private func u32(_ b: [UInt8], _ at: Int) -> Int {
    Int(b[at]) << 24 | Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3])
}

/// Rewrites type 11 and 13 of complete frames; returns the number of complete frames and whether an oversize header exists.
private func prepare(_ stream: inout [UInt8]) -> (frames: Int, oversize: Bool) {
    var pos = 0
    var frames = 0
    while pos + 4 <= stream.count {
        let length = u32(stream, pos)
        if length > 1_048_576 { return (frames, true) }
        if pos + 4 + length > stream.count { break }
        if length >= 1, stream[pos + 4] == 11 || stream[pos + 4] == 13 { stream[pos + 4] = 0x63 }
        frames += 1
        pos += 4 + length
    }
    return (frames, false)
}

private func run(_ stream: [UInt8], chunk: Int) -> (replies: [Data], raw: Data) {
    let channel = EmbeddedChannel(handler: AgentServerHandler(provider: NoIdentities()))
    var offset = 0
    while offset < stream.count {
        let end = min(stream.count, offset + chunk)
        try? channel.writeInbound(ByteBuffer(bytes: stream[offset..<end]))
        offset = end
    }
    var raw = Data()
    var replies: [Data] = []
    while let out = try? channel.readOutbound(as: ByteBuffer.self) {
        let bytes = Data(out.readableBytesView)
        raw.append(bytes)
        replies.append(bytes)
    }
    _ = try? channel.finish()
    return (replies, raw)
}

private func streamMode(_ selector: UInt8, _ body: ArraySlice<UInt8>) {
    var stream = Array(body)
    let (frames, oversize) = prepare(&stream)
    let whole = run(stream, chunk: max(1, stream.count))
    for reply in whole.replies {
        let r = [UInt8](reply)
        guard r.count >= 5, u32(r, 0) == r.count - 4, r[4] == 5 || r[4] == 6 else {
            fatalError("malformed agent reply \(r)")
        }
    }
    if !oversize, whole.replies.count != frames {
        fatalError("\(frames) complete frames but \(whole.replies.count) replies")
    }
    if selector != 0, !oversize {
        let chunked = run(stream, chunk: Int(selector) % 31 + 1)
        if chunked.raw != whole.raw { fatalError("reply bytes depend on chunking") }
    }
}

private func wireMode(_ body: ArraySlice<UInt8>) {
    let all = Array(body)
    guard let countByte = all.first else { return }
    let count = min(Int(countByte), 64)
    guard all.count >= 1 + count else { return }
    let ops = Array(all[1..<(1 + count)])
    let data = Array(all[(1 + count)...])
    var reader = AgentWireReader(Data(data))
    var position = 0

    for op in ops {
        switch op & 3 {
        case 0:
            let expected: UInt32? = position + 4 <= data.count
                ? UInt32(data[position]) << 24 | UInt32(data[position + 1]) << 16 | UInt32(data[position + 2]) << 8 | UInt32(data[position + 3])
                : nil
            if expected != nil { position += 4 }
            guard reader.readUInt32() == expected else { fatalError("readUInt32 disagrees with model") }
        case 1:
            let expected: UInt8? = position < data.count ? data[position] : nil
            if expected != nil { position += 1 }
            guard reader.readByte() == expected else { fatalError("readByte disagrees with model") }
        case 2:
            let expected: Bool? = position < data.count ? data[position] != 0 : nil
            if expected != nil { position += 1 }
            guard reader.readBool() == expected else { fatalError("readBool disagrees with model") }
        default:
            // The product advances past the length word even when the body is missing; the model does the same.
            var expected: Data?
            if position + 4 <= data.count {
                let length = Int(data[position]) << 24 | Int(data[position + 1]) << 16 | Int(data[position + 2]) << 8 | Int(data[position + 3])
                position += 4
                if position + length <= data.count {
                    expected = Data(data[position..<(position + length)])
                    position += length
                }
            }
            guard reader.readString() == expected else { fatalError("readString disagrees with model") }
        }
    }

    var writer = AgentWireWriter()
    writer.writeString(Data(data))
    writer.writeUInt32(UInt32(truncatingIfNeeded: data.count))
    writer.writeByte(data.first ?? 0)
    writer.writeBool(data.count % 2 == 0)
    var back = AgentWireReader(writer.data)
    guard back.readString() == Data(data), back.readUInt32() == UInt32(truncatingIfNeeded: data.count),
        back.readByte() == (data.first ?? 0), back.readBool() == (data.count % 2 == 0)
    else { fatalError("writer/reader round trip failed") }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 4096 else { return 0 }
    let bytes = Array(UnsafeBufferPointer(start: data, count: size))
    if bytes[0] & 0x80 != 0 {
        wireMode(bytes[1...])
    } else {
        streamMode(bytes[0] & 0x7f, bytes[1...])
    }
    return 0
}
