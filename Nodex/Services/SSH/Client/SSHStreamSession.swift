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

        return AsyncThrowingStream { continuation in
            let childBox = NIOLockedValueBox<Channel?>(nil)

            continuation.onTermination = { @Sendable _ in
                if let child = childBox.withLockedValue({ $0 }) {
                    child.eventLoop.execute {
                        child.close(promise: nil)
                    }
                }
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
                            SSHSessionStreamHandler(command: command, continuation: continuation)
                        )
                        return childChannel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return childChannel.eventLoop.makeFailedFuture(error)
                    }
                }
                return childPromise.futureResult.map { child in
                    childBox.withLockedValue { $0 = child }
                    return child
                }
            }.whenFailure { error in
                continuation.finish(throwing: error)
            }
        }
    }
}

private final class SSHSessionStreamHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private var completed = false

    init(command: String, continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.command = command
        self.continuation = continuation
    }

    func channelActive(context: ChannelHandlerContext) {
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data {
            let str = String(buffer: buffer)
            continuation.yield(str)
        }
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
