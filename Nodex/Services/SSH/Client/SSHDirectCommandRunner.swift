import Foundation
import NodexCore
import NIOConcurrencyHelpers
import NIOCore
@preconcurrency import NIOSSH

private let maxOutputSize = 10 * 1024 * 1024  // 10 MB

extension SSHClient {
    func runDirectCommand(
        _ command: String,
        using connection: SSHActiveConnection,
        timeout: TimeInterval
    ) async throws -> String {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("Connection lost")
        }

        let promise = channel.eventLoop.makePromise(of: String.self)
        let completionGate = PromiseCompletionGate()
        let child = StreamChildCloser()

        let opened: EventLoopFuture<Channel> = channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
            let childPromise = channel.eventLoop.makePromise(of: Channel.self)
            sshHandler.createChannel(childPromise, channelType: .session) {
                childChannel, channelType in
                guard case .session = channelType else {
                    return childChannel.eventLoop.makeFailedFuture(
                        SSHError.commandFailed("Invalid channel type")
                    )
                }
                do {
                    try childChannel.pipeline.syncOperations.addHandlers(
                        SSHSessionCommandHandler(
                            command: command,
                            resultPromise: promise,
                            completionGate: completionGate,
                            child: child
                        ),
                        SSHSessionErrorHandler(
                            resultPromise: promise,
                            completionGate: completionGate
                        )
                    )
                    return childChannel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return childChannel.eventLoop.makeFailedFuture(error)
                }
            }
            return childPromise.futureResult
        }
        opened.whenFailure { error in
            if completionGate.tryComplete() {
                promise.fail(error)
            }
        }

        do {
            return try await withSSHTimeout(seconds: timeout, future: promise.futureResult) {
                // Nobody waits any more. A child that is still opening closes without sending its command.
                child.terminate()
                if completionGate.tryComplete() {
                    promise.fail(CancellationError())
                }
            }
        } catch {
            if let sshError = error as? SSHError, case .timeout = sshError, !child.isAttached {
                // The server did not even open the channel: the connection is dead, not the command slow.
                await dropUnanswering(connection, channel: channel)
            }
            throw error
        }
    }

    func runWithStatusFallback(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval
    ) async throws -> PTYCommandResult {
        let id = UUID().uuidString
        let marker = "__NODEX_STATUS__\(id)__"
        let wrapped = "\(rawCommand)\n_ns=$?\nprintf '\n\(marker)%d\n' \"$_ns\""
        let output = try await executeDirect(
            on: server, rawCommand: LoginShellPolicy.portableScript(wrapped), timeout: timeout)
        if let parsed = CommandStatusParser().parse(output: output, id: id) {
            return PTYCommandResult(output: parsed.body, exitCode: parsed.exitCode)
        }
        return PTYCommandResult(output: output, exitCode: -1)
    }
}

final class PromiseCompletionGate: @unchecked Sendable {
    private let completed = NIOLockedValueBox(false)

    func tryComplete() -> Bool {
        completed.withLockedValue { value in
            if value {
                return false
            }
            value = true
            return true
        }
    }
}

final class SSHSessionCommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let resultPromise: EventLoopPromise<String>
    private let completionGate: PromiseCompletionGate
    private var outputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
    private let child: StreamChildCloser
    private var exitStatus: Int?
    private var exitSignal: String?

    init(
        command: String,
        resultPromise: EventLoopPromise<String>,
        completionGate: PromiseCompletionGate,
        child: StreamChildCloser
    ) {
        self.command = command
        self.resultPromise = resultPromise
        self.completionGate = completionGate
        self.child = child
    }

    func channelActive(context: ChannelHandlerContext) {
        // Attached before the exec request: a caller that has given up runs nothing on the server.
        guard child.attach(context.channel) else { return }
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(var buffer) = data.data,
            let bytes = buffer.readBytes(length: buffer.readableBytes)
        {
            outputBuffer.append(bytes)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = event.exitStatus
        } else if let event = event as? SSHChannelRequestEvent.ExitSignal {
            // Sent in place of an exit status. The name is the server's text: only what a signal name can hold.
            exitSignal = String(event.signalName.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16))
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        guard completionGate.tryComplete() else { return }
        let output = outputBuffer.result().text
        if let status = exitStatus {
            if status == 0 {
                resultPromise.succeed(output)
            } else {
                resultPromise.fail(SSHError.commandFailed("Exit \(status): \(output)"))
            }
        } else if let exitSignal {
            resultPromise.fail(SSHError.commandFailed("Ended by signal \(exitSignal) on the server: \(output)"))
        } else {
            resultPromise.fail(
                SSHError.connectionFailed("Session closed before receiving exit status")
            )
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard completionGate.tryComplete() else { return }
        if let sshError = error as? SSHError {
            resultPromise.fail(sshError)
        } else {
            resultPromise.fail(SSHError.connectionFailed(error.localizedDescription))
        }
        context.close(promise: nil)
    }
}

private final class SSHSessionErrorHandler: ChannelInboundHandler {
    typealias InboundIn = NIOAny
    private let promise: EventLoopPromise<String>
    private let completionGate: PromiseCompletionGate

    init(resultPromise: EventLoopPromise<String>, completionGate: PromiseCompletionGate) {
        self.promise = resultPromise
        self.completionGate = completionGate
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard completionGate.tryComplete() else { return }
        if let sshError = error as? SSHError {
            promise.fail(sshError)
        } else {
            promise.fail(SSHError.connectionFailed(error.localizedDescription))
        }
        context.close(promise: nil)
    }
}
