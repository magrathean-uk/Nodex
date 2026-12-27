import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Issue #26 item 2 (D74): a live stream (`journalctl -f`) whose consumer stops while its child channel is
/// still opening. SSHClient.executeStream records the stop and the child under one lock (StreamChildCloser),
/// so the child is closed as soon as it exists and nothing keeps running on the server.
struct StreamCancelTests {
    static func openChild() throws -> EmbeddedChannel {
        let child = EmbeddedChannel()
        try child.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        return child
    }

    static func isOpen(_ child: EmbeddedChannel) -> Bool {
        child.embeddedEventLoop.run()
        return child.isActive
    }

    @Test
    func childOpeningAfterTheConsumerStoppedIsClosed() throws {
        let closer = StreamChildCloser()
        closer.terminate()  // onTermination while the child is still opening
        let child = try Self.openChild()
        closer.attach(child)  // the child promise resolves afterwards
        #expect(!Self.isOpen(child))
    }

    @Test
    func childAlreadyOpenIsClosedWhenTheConsumerStops() throws {
        let closer = StreamChildCloser()
        let child = try Self.openChild()
        closer.attach(child)
        #expect(Self.isOpen(child))
        closer.terminate()
        #expect(!Self.isOpen(child))
    }

    /// The wiring in executeStream (an actor this package cannot open a real SSH channel for): onTermination
    /// stops the closer, and the child's stream handler shares it (it attaches the child before exec, D75).
    @Test
    func executeStreamRoutesTheChildThroughTheCloser() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let raw = try String(
            contentsOf: root.appendingPathComponent("Nodex/Services/SSH/Client/SSHStreamSession.swift"), encoding: .utf8)
        // Comments stripped, so a commented-out call does not pass.
        let source = raw.split(separator: "\n").map { line -> Substring in
            line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
        }.joined(separator: "\n")
        let termination = try #require(source.range(of: "continuation.onTermination = { @Sendable _ in"))
        let afterTermination = source[termination.upperBound...]
        #expect(afterTermination.prefix(80).contains("streamChild.terminate()"))
        #expect(source.contains("SSHSessionStreamHandler(command: command, continuation: continuation, streamChild: streamChild, unread: unread)"))
        #expect(source.contains("return unread.counting(pieces)"))
    }

    /// A server that answers the command with a refusal and leaves the channel open: the stream ends with an
    /// error and the child closes, so the caller can report it and try again later.
    @Test
    func refusedCommandEndsTheStream() async throws {
        let refused = try Self.refusedStream()
        #expect(!refused.isOpen)
        await #expect(throws: SSHError.self) {
            for try await _ in refused.stream {}
        }
    }

    private static func refusedStream() throws -> (stream: AsyncThrowingStream<String, Error>, isOpen: Bool) {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let child = EmbeddedChannel()
        try child.pipeline.syncOperations.addHandler(
            SSHSessionStreamHandler(
                command: "journalctl -f", continuation: continuation, streamChild: StreamChildCloser()))
        try child.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        child.pipeline.fireUserInboundEventTriggered(ChannelFailureEvent())
        return (stream, isOpen(child))
    }

    /// Records the exec requests the stream handler sends toward the server.
    final class ExecRecorder: ChannelOutboundHandler {
        typealias OutboundIn = Any
        var execs = 0
        func triggerUserOutboundEvent(context: ChannelHandlerContext, event: Any, promise: EventLoopPromise<Void>?) {
            if event is SSHChannelRequestEvent.ExecRequest { execs += 1 }
            promise?.succeed(())
        }
    }

    /// The real stream handler on a child that becomes active: (stopped) the consumer stopped while the child
    /// was opening, so no exec is sent and the child closes; (live) the command starts, and a stop afterwards
    /// closes the child, before the open promise has handed the child to anyone (D75).
    @Test(arguments: [true, false])
    func streamHandlerAttachesBeforeItsExecRequest(stoppedFirst: Bool) throws {
        let closer = StreamChildCloser()
        let (_, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let recorder = ExecRecorder()
        let child = EmbeddedChannel()
        try child.pipeline.syncOperations.addHandler(recorder)
        try child.pipeline.syncOperations.addHandler(
            SSHSessionStreamHandler(command: "journalctl -f", continuation: continuation, streamChild: closer))
        if stoppedFirst { closer.terminate() }
        try child.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        #expect(recorder.execs == (stoppedFirst ? 0 : 1))
        if !stoppedFirst {
            #expect(Self.isOpen(child))
            closer.terminate()
        }
        #expect(!Self.isOpen(child))
    }
}
