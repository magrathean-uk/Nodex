import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
import NIOPosix
import Testing

/// PTYShellSession.swift is linked into this folder. Its close must not wait for the server's answer: a
/// disconnect closes its shells before the connection, so a dead server would hold up every later connect.
struct ShellCloseTests {
    /// A peer that never answers the close: the promise stays open until the test releases it.
    final class UnansweredClose: ChannelOutboundHandler, @unchecked Sendable {
        typealias OutboundIn = Any
        let requested = NIOLockedValueBox(false)
        // Used on the event loop only.
        private var held: EventLoopPromise<Void>?
        private var released = false

        func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
            if released {
                context.close(mode: mode, promise: promise)
                return
            }
            held = promise
            requested.withLockedValue { $0 = true }
        }

        func release() {
            released = true
            held?.succeed(())
            held = nil
        }
    }

    static func becomesTrue(_ box: NIOLockedValueBox<Bool>) async -> Bool {
        for _ in 0..<200 {
            if box.withLockedValue({ $0 }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test
    func closeReturnsWhenThePeerNeverAnswers() async throws {
        let peer = UnansweredClose()
        // Any channel on a real event loop will do; this one listens on loopback and accepts nothing.
        let channel = try await ServerBootstrap(group: AuthTimeoutPauseTests.group)
            .serverChannelInitializer { $0.pipeline.addHandler(peer) }
            .bind(host: "127.0.0.1", port: 0).get()
        let outputBox = StreamContinuationBox<[UInt8]>()
        let output = AsyncStream<[UInt8]> { outputBox.continuation = $0 }
        let session = PTYShellSession(channel: channel, output: output, outputBox: outputBox, faults: nil)

        let returned = NIOLockedValueBox(false)
        let closing = Task {
            await session.close()
            returned.withLockedValue { $0 = true }
        }
        #expect(await Self.becomesTrue(peer.requested), "the close was never sent")
        #expect(await Self.becomesTrue(returned), "close() waited for the peer's answer")

        try await channel.eventLoop.submit { peer.release() }.get()
        await closing.value
        try await channel.close().get()
    }

    /// An error of the socket is the network's or the server's; only what the SSH library refuses is Nodex's own end.
    @Test
    func onlyAProtocolErrorCountsAsEndedByNodex() throws {
        let channel = EmbeddedChannel()
        let faults = SSHConnectionFaultHandler()
        try channel.pipeline.syncOperations.addHandler(faults)
        channel.pipeline.fireErrorCaught(IOError(errnoCode: ECONNRESET, reason: "read"))
        channel.pipeline.fireErrorCaught(ChannelError.eof)
        #expect(!faults.hasFault)
        struct Refused: Error {}
        channel.pipeline.fireErrorCaught(Refused())
        #expect(faults.hasFault)
    }
}
