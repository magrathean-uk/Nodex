import Foundation
import NIOCore
@preconcurrency import NIOSSH

final class StreamContinuationBox<Element: Sendable>: @unchecked Sendable {
    var continuation: AsyncStream<Element>.Continuation?

    func yield(_ value: sending Element) {
        continuation?.yield(value)
    }

    func finish() {
        continuation?.finish()
    }
}

final class PTYShellSession: @unchecked Sendable {
    private let channel: Channel
    private let outputBox: StreamContinuationBox<[UInt8]>
    private let connectionFault: @Sendable () -> Bool

    let output: AsyncStream<[UInt8]>

    /// True after Nodex ended the connection because of a protocol error, not the server or the network.
    var wasEndedByNodex: Bool { connectionFault() }

    init(
        channel: Channel, output: AsyncStream<[UInt8]>, outputBox: StreamContinuationBox<[UInt8]>,
        connectionFault: @escaping @Sendable () -> Bool = { false }
    ) {
        self.channel = channel
        self.connectionFault = connectionFault
        self.output = output
        self.outputBox = outputBox
    }

    func send(_ command: String) async throws {
        let buffer = channel.allocator.buffer(string: command)
        let data = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
        try await channel.writeAndFlush(data).get()
    }

    /// Does not wait: the close completes only when the server answers it, which an unreachable one never does.
    func close() async {
        outputBox.finish()
        channel.close(mode: .all, promise: nil)
    }

    func resize(columns: Int, rows: Int) {
        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0
        )
        channel.eventLoop.execute {
            self.channel.triggerUserOutboundEvent(request, promise: nil)
        }
    }
}

final class PTYInboundHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let outputBox: StreamContinuationBox<[UInt8]>
    private let terminal: String
    private let columns: Int
    private let rows: Int
    private var sentRequests = false

    init(outputBox: StreamContinuationBox<[UInt8]>, terminal: String = "xterm-256color", columns: Int = 80, rows: Int = 24) {
        self.outputBox = outputBox
        self.terminal = terminal
        self.columns = columns
        self.rows = rows
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !sentRequests else { return }
        sentRequests = true
        let terminalModes = SSHTerminalModes([
            .ECHO: 0,
            .ECHOE: 0,
            .ECHOK: 0,
            .ECHONL: 0,
            .ECHOCTL: 0,
            .ECHOKE: 0
        ])
        let ptyReq = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: false,
            term: terminal,
            terminalCharacterWidth: columns,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: terminalModes
        )
        context.triggerUserOutboundEvent(ptyReq, promise: nil)
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let sshData = unwrapInboundIn(data)
        switch sshData.data {
        case .byteBuffer(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                outputBox.yield(bytes)
            }
        default:
            break
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        outputBox.finish()
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        outputBox.finish()
    }
}
