import Foundation
import NIOCore
import NIOEmbedded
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
    /// stops the closer, the child promise hands it the child, and the handler checks it before exec.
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
        #expect(source.range(of: #"childPromise\.futureResult\.map \{ child in\s+streamChild\.attach\(child\)"#,
                             options: .regularExpression) != nil)
        #expect(source.range(of: #"func channelActive\(context: ChannelHandlerContext\) \{\s+guard !streamChild\.isTerminated"#,
                             options: .regularExpression) != nil)
    }
}
