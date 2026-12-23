import Foundation
import Testing

@testable import NodexCore

struct NetworkStreamRateMeterTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    private func frame(uptime: String?, rx: Int64, tx: Int64) -> String {
        """
        \(uptime.map { "\($0) 1.00\n" } ?? "")Inter-|   Receive                 |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets
          eth0: \(rx) 10 0 0 0 0 0 0 \(tx) 10 0 0 0 0 0 0

        """
    }

    /// Two frames that a slow link delivered together were still half a second apart on the host.
    @Test func delayedFramesAreDividedByTheHostsClock() {
        var meter = NetworkStreamRateMeter()
        let first = meter.rates(from: frame(uptime: "100.00", rx: 0, tx: 0), receivedAt: start)
        let second = meter.rates(
            from: frame(uptime: "100.50", rx: 500_000, tx: 1_000), receivedAt: start.addingTimeInterval(0.001))
        #expect(first?.isEmpty == true)
        #expect(second?["eth0"]?.rx == 1_000_000)
        #expect(second?["eth0"]?.tx == 2_000)
    }

    /// Without the host's clock only the arrival is known: a burst gives no rate, and the frame after it is
    /// measured from the newest one.
    @Test func burstWithoutAClockGivesNoRate() {
        var meter = NetworkStreamRateMeter()
        _ = meter.rates(from: frame(uptime: nil, rx: 0, tx: 0), receivedAt: start)
        let burst = meter.rates(
            from: frame(uptime: nil, rx: 500_000, tx: 0), receivedAt: start.addingTimeInterval(0.125))
        let next = meter.rates(
            from: frame(uptime: nil, rx: 1_000_000, tx: 0), receivedAt: start.addingTimeInterval(0.625))
        #expect(burst?.isEmpty == true)
        #expect(next?["eth0"]?.rx == 1_000_000)
    }

    @Test func frameWithoutAReadableInterfaceIsNoReading() {
        var meter = NetworkStreamRateMeter()
        let refused = meter.rates(from: "100.00 1.00\ncat: /proc/net/dev: Permission denied\n", receivedAt: start)
        let empty = meter.rates(from: "", receivedAt: start)
        #expect(refused == nil)
        #expect(empty == nil)
    }

    @Test func hostileNumbersGiveNoRateAndDoNotTrap() {
        var meter = NetworkStreamRateMeter()
        _ = meter.rates(from: frame(uptime: "nan", rx: .min, tx: .min), receivedAt: start)
        _ = meter.rates(from: frame(uptime: "inf", rx: 0, tx: 0), receivedAt: start)
        let top = meter.rates(from: frame(uptime: "-1", rx: .max, tx: .max), receivedAt: start.addingTimeInterval(0.5))
        #expect(top?["eth0"]?.rx == Int64.max)
        let back = meter.rates(from: frame(uptime: nil, rx: 5, tx: 5), receivedAt: start.addingTimeInterval(1))
        #expect(back?.isEmpty == true)
    }

    /// Runs the real command with a `sleep` that takes whole seconds only, and with one that takes nothing.
    /// The processor limit stops a loop that runs without a pause.
    @Test(arguments: zip(["[ \"$1\" = 1 ] && exec /bin/sleep 1", "exit 1"], [2, 1]))
    func loopNeverRunsWithoutAPause(sleep: String, frames: Int) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // The stub counts the frames by its `sleep 1` calls and fails at the last one, which ends the loop.
        let stub = dir.appendingPathComponent("sleep")
        let count = dir.appendingPathComponent("count").path
        let body = """
            #!/bin/sh
            [ "$1" = 1 ] && echo x >> '\(count)'
            [ "$1" = 1 ] && [ "$(/usr/bin/wc -l < '\(count)')" -ge \(frames) ] && exit 1
            \(sleep)
            """
        try body.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "ulimit -t 5; " + NetworkStreamRateMeter.command]
        process.environment = ["PATH": dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 1)
        let markers = String(decoding: data, as: UTF8.self).components(separatedBy: NetworkStreamRateMeter.marker)
        #expect(markers.count - 1 == frames)
    }
}
