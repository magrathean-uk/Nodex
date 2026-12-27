import Foundation
import NIOConcurrencyHelpers
import NIOCore
@preconcurrency import NIOSSH

final class StreamContinuationBox<Element: Sendable>: @unchecked Sendable {
    var continuation: AsyncStream<Element>.Continuation?
    let unread = UnreadOutput()

    func yield(_ value: sending Element) {
        continuation?.yield(value)
    }

    func finish() {
        continuation?.finish()
    }
}

/// Output that has left the channel and waits for its reader. Past `limit` the channel stops reading, so that the server
/// waits instead of the app keeping whatever it sends; at half of it reading goes on.
final class UnreadOutput: Sendable {
    static let limit = 1 << 20
    private let state = NIOLockedValueBox<(bytes: Int, isPaused: Bool, channel: Channel?)>((0, false, nil))

    /// On the event loop of `channel`, for each piece that goes to the reader.
    func added(_ bytes: Int, from channel: Channel) {
        let pause = state.withLockedValue { state in
            state.bytes += bytes
            state.channel = channel
            guard state.bytes > Self.limit, !state.isPaused else { return false }
            state.isPaused = true
            return true
        }
        if pause { apply(to: channel) }
    }

    /// The reader has dealt with a piece.
    func taken(_ bytes: Int) {
        let resumed = state.withLockedValue { state -> Channel? in
            state.bytes -= bytes
            guard state.isPaused, state.bytes <= Self.limit / 2 else { return nil }
            state.isPaused = false
            return state.channel
        }
        if let resumed { resumed.eventLoop.execute { self.apply(to: resumed) } }
    }

    /// Reads the state again: another piece may have come in before a late call runs.
    private func apply(to channel: Channel) {
        let reads = !state.withLockedValue { $0.isPaused }
        channel.setOption(ChannelOptions.autoRead, value: reads).whenSuccess { if reads { channel.read() } }
    }
}

final class PTYShellSession: @unchecked Sendable {
    private let channel: Channel
    private let outputBox: StreamContinuationBox<[UInt8]>
    private let connectionFault: @Sendable () -> Bool

    let output: AsyncStream<[UInt8]>

    /// The reader calls this for each chunk it has dealt with. Without it the server is made to wait.
    func didRead(_ chunk: [UInt8]) { outputBox.unread.taken(chunk.count) }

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
                outputBox.unread.added(bytes.count, from: context.channel)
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
