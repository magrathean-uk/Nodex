import Foundation
import Testing

/// The storage part of the static poll, the app's own script (SSHCommands.swift) run by /bin/sh with stand-ins
/// for `df` and `timeout`.
struct StaticPollStorageTests {
    static func poll(df: String, limit: TimeInterval = 60) throws -> (output: String, status: Int32) {
        let script = try CommandFallbackRuntimeTests.run("print(SSHCommand.staticPoll.raw)", withCallers: true)
            .joined(separator: "\n")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-df-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The stand-in for df ends with 124, as timeout does for a command that it had to stop.
        for (name, body) in [("df", df), ("timeout", "shift; \"$@\"")] {
            let file = folder.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = ["PATH": folder.path + ":/usr/bin:/bin"]
        let result = try SourceHarness.outputs(of: process, within: limit)
        return (result.output, result.status)
    }

    static let root = "echo Filesystem; echo '/dev/sda1 ext4 1000 400 600 40% /'"

    /// A network drive does not answer: the local file systems still arrive, the list says that it is incomplete,
    /// and the poll does not fail.
    @Test(.timeLimit(.minutes(5)))
    func anUnansweredDriveLeavesTheLocalFileSystems() throws {
        let result = try Self.poll(df: "case \" $* \" in *' -l '*) \(Self.root);; *) exit 124;; esac")
        let storage = try #require(result.output.components(separatedBy: "[DF]\n").last)
        #expect(storage.contains("/dev/sda1 ext4 1000 400 600 40% /"))
        #expect(storage.contains("\n[DF_INCOMPLETE]\n"))
        #expect(result.output.contains("[NET_STATE]\n"))
        #expect(result.status == 0)
    }

    /// df also fails when it may not read one mount, but it lists the others.
    @Test(.timeLimit(.minutes(5)))
    func aListWithOneRefusedMountIsComplete() throws {
        let result = try Self.poll(df: "\(Self.root); exit 1")
        #expect(result.output.contains("/dev/sda1 ext4 1000 400 600 40% /"))
        #expect(!result.output.contains("[DF_INCOMPLETE]"))
        #expect(result.status == 0)
    }

    /// The stand-in for `timeout` stops nothing, so a df that never ends holds the script until the limit.
    @Test(.timeLimit(.minutes(5)))
    func aPollThatNeverEndsIsStopped() {
        let error = #expect(throws: SourceHarnessError.self) { try Self.poll(df: "sleep 300", limit: 5) }
        #expect(error?.description.contains("stopped after 5 seconds") == true)
    }
}
