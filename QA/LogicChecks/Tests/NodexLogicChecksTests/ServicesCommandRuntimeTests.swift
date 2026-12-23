import Foundation
import Testing

/// The services listing, the app's own script (SSHCommands.swift) run by /bin/sh with a stand-in for systemctl that
/// notes each call.
struct ServicesCommandRuntimeTests {
    private static func list(json: String) throws -> (output: String, calls: [String]) {
        let script = try CommandFallbackRuntimeTests.run("print(SSHCommand.services.raw)", withCallers: true)
            .joined(separator: "\n")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-services-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = folder.appendingPathComponent("calls")
        let systemctl = folder.appendingPathComponent("systemctl")
        try """
            #!/bin/sh
            echo "$*" >> '\(calls.path)'
            case " $* " in
              *' --output=json '*) \(json);;
              *' list-unit-files '*) echo 'backup.service disabled enabled';;
              *) echo 'web.service loaded failed failed Web server';;
            esac
            """.write(to: systemctl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: systemctl.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = ["PATH": folder.path + ":/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let noted = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init)
        return (text, noted)
    }

    @Test(.timeLimit(.minutes(5)))
    func aServerWithJSONListsItsUnitsOnce() throws {
        let result = try Self.list(json: #"echo '[{"unit":"web.service"}]'"#)
        #expect(result.output.hasPrefix("[SERVICES]\n[{\"unit\":\"web.service\"}]\n"))
        #expect(result.output.contains("\n[SERVICES_END]\n"))
        #expect(result.output.contains("\n[SERVICES_INSTALLED]\nbackup.service"))
        #expect(result.calls.filter { !$0.hasPrefix("list-unit-files") }.count == 1, "\(result.calls)")
    }

    /// systemd before JSON listings: it refuses the option, or accepts it and prints its table.
    @Test(.timeLimit(.minutes(5)), arguments: ["exit 1", "echo 'UNIT LOAD ACTIVE SUB DESCRIPTION'"])
    func aServerWithoutJSONFallsBackToThePlainListings(json: String) throws {
        let result = try Self.list(json: json)
        #expect(result.output.hasPrefix("[SERVICES]\nweb.service loaded failed failed Web server\n"), "\(result.output)")
        #expect(result.output.contains("\n[SERVICES_END]\n"))
        #expect(result.output.contains("\n[SERVICES_FAILED]\nweb.service loaded failed failed Web server\n"))
    }
}
