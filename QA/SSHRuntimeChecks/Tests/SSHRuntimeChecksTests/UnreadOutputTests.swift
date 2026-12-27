import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// A server that sends faster than the app reads has to wait. Over a real socket, whose reads stop as those of an SSH
/// channel do.
struct UnreadOutputTests {
    private static let total = 32 << 20
    /// The limit, and what the event loop had already read when it was reached.
    private static let most = UnreadOutput.limit + (2 << 20)

    /// Turns what the socket brings into what an SSH channel brings, and counts it.
    private final class SSHDataFromSocket: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias InboundOut = SSHChannelData
        let received = NIOLockedValueBox(0)

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            received.withLockedValue { $0 += buffer.readableBytes }
            context.fireChannelRead(wrapInboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))))
        }
    }

    /// Sends `total` bytes to whoever connects, then closes.
    private static func talkativeServer() async throws -> Channel {
        try await ServerBootstrap(group: AuthTimeoutPauseTests.group).childChannelInitializer { channel in
            let piece = ByteBuffer(repeating: UInt8(ascii: "x"), count: 1 << 16)
            for _ in 0..<(total >> 16) - 1 { channel.write(piece, promise: nil) }
            channel.writeAndFlush(piece).whenComplete { _ in channel.close(promise: nil) }
            return channel.eventLoop.makeSucceededVoidFuture()
        }.bind(host: "127.0.0.1", port: 0).get()
    }

    /// Waits until nothing more arrives, and returns how much did.
    private static func settled(_ source: SSHDataFromSocket) async throws -> Int {
        var last = -1
        for _ in 0..<100 {
            let now = source.received.withLockedValue { $0 }
            if now > 0, now == last { return now }
            last = now
            try await Task.sleep(for: .milliseconds(200))
        }
        return last
    }

    private static func connect(
        to server: Channel, _ source: SSHDataFromSocket, _ handler: @escaping @Sendable () -> any ChannelHandler
    ) async throws -> Channel {
        try await ClientBootstrap(group: AuthTimeoutPauseTests.group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(source)
                    try channel.pipeline.syncOperations.addHandler(handler())
                }
            }
            .connect(to: try #require(server.localAddress)).get()
    }

    @Test
    func shellOutputWaitsForItsReader() async throws {
        let server = try await Self.talkativeServer(), source = SSHDataFromSocket()
        let box = StreamContinuationBox<[UInt8]>()
        let output = AsyncStream<[UInt8]> { box.continuation = $0 }
        let channel = try await Self.connect(to: server, source) { PTYInboundHandler(outputBox: box) }
        let session = PTYShellSession(channel: channel, output: output, outputBox: box)
        let waiting = try await Self.settled(source)
        #expect(waiting < Self.most, "\(waiting) bytes were kept without a reader")
        var read = 0
        for await chunk in session.output {
            read += chunk.count
            session.didRead(chunk)
        }
        #expect(read == Self.total)
        try await server.close().get()
    }

    @Test
    func liveStreamWaitsForItsReader() async throws {
        let server = try await Self.talkativeServer(), source = SSHDataFromSocket()
        let unread = UnreadOutput()
        let (pieces, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        _ = try await Self.connect(to: server, source) {
            SSHSessionStreamHandler(
                command: "journalctl -f", continuation: continuation, streamChild: StreamChildCloser(), unread: unread)
        }
        let waiting = try await Self.settled(source)
        #expect(waiting < Self.most, "\(waiting) bytes were kept without a reader")
        var read = 0
        for try await piece in unread.counting(pieces) { read += piece.utf8.count }
        #expect(read == Self.total)
        try await server.close().get()
    }
}
