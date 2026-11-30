import Foundation
import NodexCore
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

// Interactive shell session opening (moved out of RealSSHExecutor.swift unchanged).
extension SSHClient {
    func openShellSession(for host: HostConfig) async throws -> PTYShellSession {
        let connection = try await resolveConnection(for: host)
        return try await openShellSession(using: connection, host: host)
    }

    func openShellSession(using connection: SSHActiveConnection, host: HostConfig) async throws
        -> PTYShellSession
    {
        guard let rootChannel = connection.channel, rootChannel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let outputBox = StreamContinuationBox<[UInt8]>()
            let outputStream = AsyncStream<[UInt8]> { streamContinuation in
                outputBox.continuation = streamContinuation
            }

            rootChannel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { handlerResult in
                switch handlerResult {
                case .failure(let error):
                    outputBox.finish()
                    continuation.resume(throwing: error)
                case .success(let sshHandler):
                    let childPromise = rootChannel.eventLoop.makePromise(of: Channel.self)
                    sshHandler.createChannel(childPromise, channelType: .session) {
                        childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(
                                SSHError.commandFailed("Invalid channel type"))
                        }
                        return childChannel.pipeline.addHandler(
                            PTYInboundHandler(outputBox: outputBox))
                    }

                    childPromise.futureResult.whenComplete { result in
                        switch result {
                        case .success(let child):
                            let session = PTYShellSession(
                                channel: child,
                                output: outputStream,
                                outputBox: outputBox
                            )
                            continuation.resume(returning: session)
                        case .failure(let error):
                            outputBox.finish()
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }
}
