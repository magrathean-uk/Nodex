import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// The real handler of a command on its own exec channel (SSHDirectCommandRunner.swift).
struct DirectCommandTests {
    struct Command {
        let child: EmbeddedChannel
        let closer: StreamChildCloser
        let recorder: StreamCancelTests.ExecRecorder
        let result: EventLoopPromise<String>
    }

    /// The command's channel, not open yet.
    static func command() throws -> Command {
        let child = EmbeddedChannel()
        let closer = StreamChildCloser()
        let recorder = StreamCancelTests.ExecRecorder()
        let result = child.embeddedEventLoop.makePromise(of: String.self)
        try child.pipeline.syncOperations.addHandler(recorder)
        try child.pipeline.syncOperations.addHandler(
            SSHSessionCommandHandler(
                command: "df -B1 -PT", resultPromise: result, completionGate: PromiseCompletionGate(), child: closer))
        return Command(child: child, closer: closer, recorder: recorder, result: result)
    }

    static func open(_ command: Command) throws {
        try command.child.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 22)).wait()
        command.child.embeddedEventLoop.run()
    }

    /// The caller timed out or was cancelled while the server was still opening the channel: the command is not
    /// sent and the late channel closes.
    @Test
    func commandWhoseCallerGaveUpIsNotSent() throws {
        let command = try Self.command()
        #expect(!command.closer.isAttached)
        command.closer.terminate()
        try Self.open(command)
        #expect(command.recorder.execs == 0)
        #expect(!command.child.isActive)
        #expect(throws: SSHError.self) { try command.result.futureResult.wait() }
    }

    /// A command that a signal ended is the command's failure, with what it printed, not the connection's.
    @Test
    func commandEndedByASignalIsNotAConnectionFailure() throws {
        let command = try Self.command()
        try Self.open(command)
        #expect(command.recorder.execs == 1)
        #expect(command.closer.isAttached)
        try command.child.writeInbound(
            SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(string: "partial output"))))
        command.child.pipeline.fireUserInboundEventTriggered(
            SSHChannelRequestEvent.ExitSignal(signalName: "KI\nLL", errorMessage: "", language: "", dumpedCore: false))
        command.child.close(promise: nil)
        command.child.embeddedEventLoop.run()
        do {
            _ = try command.result.futureResult.wait()
            Issue.record("a command ended by a signal succeeded")
        } catch SSHError.commandFailed(let message) {
            #expect(message.contains("signal KILL "))
            #expect(message.contains("partial output"))
        }
    }
}
