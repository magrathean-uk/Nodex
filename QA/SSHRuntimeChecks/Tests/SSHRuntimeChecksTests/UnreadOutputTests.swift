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
    /// What the app may keep without a reader, and what the event loop had already read by then. A number of its own,
    /// so that a higher limit in the app does not pass unseen.
    private static let most = 3 << 20

    /// `total` bytes in records of eight digits that count up, so that no two parts are the same.
    private static let sent: [UInt8] = {
        var record = Array("00000000".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(total)
        while bytes.count < total {
            bytes += record
            var digit = record.count - 1
            while record[digit] == UInt8(ascii: "9") {
                record[digit] = UInt8(ascii: "0")
                digit -= 1
            }
            record[digit] += 1
        }
        return bytes
    }()

    /// Compares what arrives with what was sent, piece by piece.
    private struct Received: Sendable {
        var count = 0
        /// Where the piece starts that is not what was sent there.
        var wrongAt: Int?
        var isComplete: Bool { wrongAt == nil && count == total }

        mutating func take(_ piece: [UInt8]) { piece.withUnsafeBytes { compare($0) } }

        mutating func take(_ piece: String) {
            var piece = piece
            piece.withUTF8 { compare(UnsafeRawBufferPointer($0)) }
        }

        private mutating func compare(_ piece: UnsafeRawBufferPointer) {
            defer { count += piece.count }
            guard wrongAt == nil, let start = piece.baseAddress else { return }
            let isSame = count + piece.count <= total && sent.withUnsafeBytes {
                memcmp($0.baseAddress! + count, start, piece.count) == 0
            }
            if !isSame { wrongAt = count }
        }
    }

    private struct Stalled: Error {}

    /// The result of `work`, or `Stalled` after `limit`. `work` has to end when it is cancelled, as a read of a stream
    /// does.
    private static func within<T: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw Stalled()
            }
            return try #require(try await group.next())
        }
    }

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

    /// Sends `sent` to whoever connects, then closes.
    private static func talkativeServer() async throws -> Channel {
        let all = ByteBuffer(bytes: sent)
        return try await ServerBootstrap(group: AuthTimeoutPauseTests.group).childChannelInitializer { channel in
            let size = 1 << 16
            for start in stride(from: 0, to: total, by: size) {
                channel.write(all.getSlice(at: start, length: size)!, promise: nil)
            }
            channel.writeAndFlush(ByteBuffer()).whenComplete { _ in channel.close(promise: nil) }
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

    /// Connects `handler` to a talkative server, waits until it has stopped sending and lets `read` go on from there.
    /// Both ends are closed afterwards, whether `read` succeeds or not.
    private static func connected(
        _ handler: @escaping @Sendable () -> any ChannelHandler,
        observe: (Channel) -> Void = { _ in },
        read: (Channel) async throws -> Void
    ) async throws {
        let server = try await talkativeServer(), source = SSHDataFromSocket()
        observe(server)
        var client: Channel?
        let result: Result<Void, any Error>
        do {
            let channel = try await ClientBootstrap(group: AuthTimeoutPauseTests.group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(source)
                        try channel.pipeline.syncOperations.addHandler(handler())
                    }
                }
                .connect(to: try #require(server.localAddress)).get()
            client = channel
            let waiting = try await settled(source)
            #expect(waiting < most, "\(waiting) bytes were kept without a reader")
            result = .success(try await read(channel))
        } catch {
            result = .failure(error)
        }
        // The client is closed already when the server had sent everything.
        try? await client?.close().get()
        try await server.close().get()
        try result.get()
    }

    /// `counts` is false for a reader that never says what it has read, so that the server waits for good.
    private static func readShell(
        counts: Bool = true, limit: Duration = .seconds(60), observe: (Channel) -> Void = { _ in }
    ) async throws -> Received {
        let box = StreamContinuationBox<[UInt8]>()
        let output = AsyncStream<[UInt8]> { box.continuation = $0 }
        var received = Received()
        try await connected({ PTYInboundHandler(outputBox: box) }, observe: observe) { channel in
            let session = PTYShellSession(channel: channel, output: output, outputBox: box)
            received = try await within(limit) {
                var received = Received()
                for await chunk in session.output {
                    received.take(chunk)
                    if counts { session.didRead(chunk) }
                }
                return received
            }
        }
        return received
    }

    private static func readLiveStream(
        counts: Bool = true, limit: Duration = .seconds(60), observe: (Channel) -> Void = { _ in }
    ) async throws -> Received {
        let unread = UnreadOutput()
        let (pieces, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        var received = Received()
        try await connected({
            SSHSessionStreamHandler(
                command: "journalctl -f", continuation: continuation, streamChild: StreamChildCloser(), unread: unread)
        }, observe: observe) { _ in
            received = try await within(limit) {
                var received = Received()
                for try await piece in counts ? unread.counting(pieces) : pieces { received.take(piece) }
                return received
            }
        }
        return received
    }

    @Test
    func shellOutputWaitsForItsReader() async throws {
        let received = try await Self.readShell()
        #expect(received.isComplete, "\(received)")
    }

    @Test
    func liveStreamWaitsForItsReader() async throws {
        let received = try await Self.readLiveStream()
        #expect(received.isComplete, "\(received)")
    }

    /// The server waits for a reader that never goes on: the drain fails at its limit, and the listener is closed.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aStalledReaderFailsAtItsLimit(shell: Bool) async throws {
        var listener: Channel?
        await #expect(throws: Stalled.self) {
            if shell {
                _ = try await Self.readShell(counts: false, limit: .seconds(1)) { listener = $0 }
            } else {
                _ = try await Self.readLiveStream(counts: false, limit: .seconds(1)) { listener = $0 }
            }
        }
        #expect(try #require(listener).isActive == false)
    }

    /// The comparison itself: two blocks in the wrong order, one lost and one sent twice in place of another.
    @Test
    func corruptOutputIsNoticed() {
        let size = 1 << 16
        let blocks = stride(from: 0, to: Self.total, by: size).map { Array(Self.sent[$0..<$0 + size]) }
        func isComplete(_ change: (inout [[UInt8]]) -> Void) -> Bool {
            var blocks = blocks
            change(&blocks)
            var received = Received()
            for block in blocks { received.take(block) }
            return received.isComplete
        }
        #expect(isComplete { _ in })
        #expect(!isComplete { $0.swapAt(3, 4) })
        #expect(!isComplete { $0.remove(at: 3) })
        #expect(!isComplete { $0[4] = $0[3] })
        #expect(!isComplete { $0.append($0[3]) })
    }
}
