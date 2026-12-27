import Foundation
import NIOConcurrencyHelpers
import NIOCore
@preconcurrency import NIOSSH

extension SSHClient {
    func executeStream(
        on server: HostConfig,
        command: String
    ) async throws -> AsyncThrowingStream<String, Error> {
        let connection = try await resolveConnection(for: server)
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }

        let unread = UnreadOutput()
        let pieces = AsyncThrowingStream<String, Error> { continuation in
            let streamChild = StreamChildCloser()

            continuation.onTermination = { @Sendable _ in
                streamChild.terminate()
            }

            channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                let childPromise = channel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(childPromise, channelType: .session) {
                    childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(
                            SSHError.commandFailed("Invalid channel type")
                        )
                    }
                    do {
                        try childChannel.pipeline.syncOperations.addHandler(
                            SSHSessionStreamHandler(command: command, continuation: continuation, streamChild: streamChild, unread: unread)
                        )
                        return childChannel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return childChannel.eventLoop.makeFailedFuture(error)
                    }
                }
                return childPromise.futureResult
            }.whenFailure { error in
                continuation.finish(throwing: error)
            }
        }
        return unread.counting(pieces)
    }
}

extension UnreadOutput {
    /// The same pieces, each of them counted as read when the reader asks for the next one.
    func counting(_ pieces: AsyncThrowingStream<String, Error>) -> AsyncThrowingStream<String, Error> {
        let source = PieceReader(pieces)
        return AsyncThrowingStream { try await source.next(self) }
    }

    /// One reader at a time: the stream around it asks for the next piece only after the last one.
    private final class PieceReader: @unchecked Sendable {
        private var iterator: AsyncThrowingStream<String, Error>.Iterator
        private var lastBytes = 0

        init(_ pieces: AsyncThrowingStream<String, Error>) { iterator = pieces.makeAsyncIterator() }

        func next(_ unread: UnreadOutput) async throws -> String? {
            unread.taken(lastBytes)
            lastBytes = 0
            let piece = try await iterator.next()
            lastBytes = piece?.utf8.count ?? 0
            return piece
        }
    }
}

/// A stream's or direct command's child channel and whether its consumer has stopped, under one lock (D74, issue #26 item 2).
/// A consumer that stops while the child is still opening leaves no command running: the child attaches
/// itself before its exec request, so a stop before that sends nothing and a stop after it closes the child (D75).
final class StreamChildCloser: Sendable {
    private let state = NIOLockedValueBox<(child: Channel?, terminated: Bool)>((nil, false))

    /// Whether the server has opened the child.
    var isAttached: Bool { state.withLockedValue { $0.child != nil } }

    /// The consumer stopped: close the child if it exists, or as soon as it does.
    func terminate() {
        let child = state.withLockedValue { state -> Channel? in
            state.terminated = true
            return state.child
        }
        if let child { Self.close(child) }
    }

    /// The child is active: keep it and return true, or close it at once and return false if the consumer
    /// already stopped.
    @discardableResult
    func attach(_ child: Channel) -> Bool {
        let stopped = state.withLockedValue { state -> Bool in
            state.child = child
            return state.terminated
        }
        if stopped { Self.close(child) }
        return !stopped
    }

    private static func close(_ child: Channel) {
        child.eventLoop.execute { child.close(promise: nil) }
    }
}

final class SSHSessionStreamHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let streamChild: StreamChildCloser
    private let unread: UnreadOutput
    private var completed = false

    init(
        command: String,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        streamChild: StreamChildCloser,
        unread: UnreadOutput = UnreadOutput()
    ) {
        self.command = command
        self.continuation = continuation
        self.streamChild = streamChild
        self.unread = unread
    }

    func channelActive(context: ChannelHandlerContext) {
        // Attached before the exec request in one locked step: a consumer that already stopped runs nothing on
        // the server (attach closes the child), and one that stops later closes this child (D75).
        guard streamChild.attach(context.channel) else { return }
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data {
            let str = String(buffer: buffer)
            unread.added(str.utf8.count, from: context.channel)
            continuation.yield(str)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard event is ChannelFailureEvent else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        // A server may refuse the command and leave the channel open: without this the stream would neither
        // deliver nor end.
        if !completed {
            completed = true
            continuation.finish(throwing: SSHError.commandFailed("The server refused the live stream"))
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !completed {
            completed = true
            continuation.finish()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !completed {
            completed = true
            continuation.finish(throwing: error)
        }
        context.close(promise: nil)
    }
}
