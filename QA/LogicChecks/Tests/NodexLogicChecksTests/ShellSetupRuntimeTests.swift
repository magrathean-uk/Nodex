import Foundation
import Testing

/// The start of a shell, with the app's real PTYCommandRunner and SudoSession over the fake shell of
/// ActionOutcomeRuntimeTests: what is typed first, and what happens when the shell never becomes ready.
struct ShellSetupRuntimeTests {
    static let silentScenarios = #"""
        /// The shell takes every line and answers none, as one does whose start-up files hang.
        let silent = FakeShell { _ in .silent }
        let runner = PTYCommandRunner(setupTimeout: 0.3) { PTYShellSession(shell: silent) }
        let started = Date()
        var failure: Error?
        do { _ = try await runner.run(command: "cat /proc/loadavg", timeout: 5) } catch { failure = error }
        let fast = Date().timeIntervalSince(started) < 4
        // Long enough for a second and third setup, if the runner went on opening shells.
        try? await Task.sleep(nanoseconds: 900_000_000)
        let setups = await silent.sent("__NODEX_BEGIN__")
        let sent = await silent.sent("cat /proc/loadavg")
        print("silent result=\(describe(failure)) fast=\(fast) setups=\(setups) sent=\(sent)")
        if let failure {
            let read = SSHRuntimePolicy.shouldFallback(for: failure, command: "cat /proc/loadavg", readOnly: true)
            let action = SSHRuntimePolicy.shouldFallback(for: failure, command: "kill -TERM 4242", readOnly: false)
            print("fallback read=\(read) action=\(action) unknown=\(SSHRuntimePolicy.outcomeUnknown(after: failure) != nil)")
        }
        """#

    /// The waiting command fails as not sent, once, and no further shell is opened. Only a read-only command may
    /// then go to a direct channel.
    @Test(.timeLimit(.minutes(5)))
    func shellThatNeverBecomesReadyFailsTheWaitingCommand() throws {
        ActionOutcomeRuntimeTests.expect(try ActionOutcomeRuntimeTests.run(scenarios: Self.silentScenarios), [
            "silent result=not-sent fast=true setups=1 sent=0",
            "fallback read=true action=false unknown=false",
        ])
    }

    static let typedScenarios = #"""
        let shell = FakeShell { _ in .exit(0, "") }
        let client = SSHClient(shell: shell)
        try await client.primeSudoTicket(on: HostConfig(), password: "pw", channel: .ops)
        let received = await shell.received
        print(received[0].split(separator: "\n")[0])
        let probe = received.first { $0.contains("sudo -n true") } ?? ""
        let lines = probe.split(separator: "\n").count
        print("probe lines=\(lines) redirected=\(probe.contains("sudo -n true </dev/null;")) end=\(probe.contains("__NODEX_END__"))")
        """#

    static func runShell(_ path: String, _ arguments: [String]) throws -> (output: String, errors: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/nonexistent", "HISTFILE": "/nonexistent/history"]
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (text, errorText)
    }

    static func installedShells() -> [(String, [String])] {
        let shells = [
            ("/bin/sh", ["-c"]), ("/bin/bash", ["-c"]), ("/bin/zsh", ["-f", "-c"]), ("/bin/dash", ["-c"]),
            ("/bin/ksh", ["-c"]), ("/bin/busybox", ["ash", "-c"]),
        ]
        return shells.filter { FileManager.default.isExecutableFile(atPath: $0.0) }
    }

    static let sudoEndingScenarios = #"""
        let shell = FakeShell { _ in .exit(0, "") }
        let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
        let commands = [
            "sudo echo ran", "sudo echo ran;", "sudo sh -c 'exit 7' ; ", "sudo true &", "sudo echo ran # note",
            "sudo echo \\;",
        ]
        for command in commands { _ = try await runner.run(command: command, timeout: 5) }
        for line in await shell.received where line.contains("sudo") { print(line, terminator: "") }
        await runner.close()
        """#

    /// A sudo command is typed as one line with its end marker, however the command ends: a trailing `;` or `&`,
    /// or a comment, neither breaks that line nor hides the marker, and the command's own status is reported.
    @Test(.timeLimit(.minutes(5)))
    func sudoCommandReportsItsStatusHoweverItEnds() throws {
        let lines = try ActionOutcomeRuntimeTests.run(scenarios: Self.sudoEndingScenarios)
        let expected = [
            "BEGIN\nran\nEND:0\n", "BEGIN\nran\nEND:0\n", "BEGIN\nEND:7\n", "BEGIN\nEND:0\n", "BEGIN\nran\nEND:0\n",
            "BEGIN\n;\nEND:0\n",
        ]
        try #require(lines.count == expected.count, "\(lines)")
        let shells = Self.installedShells()
        #expect(!shells.isEmpty)
        for (path, arguments) in shells {
            for (line, output) in zip(lines, expected) {
                // A stand-in for sudo that runs its arguments as they are.
                let result = try Self.runShell(path, arguments + ["sudo() { \"$@\"; }\n" + line])
                let printed = result.output.replacingOccurrences(
                    of: "__NODEX_(BEGIN|END)__[0-9A-F-]+__", with: "$1", options: .regularExpression)
                #expect(printed == output, "\(path): \(line)\n\(result.errors)")
            }
        }
    }

    /// The first line typed into a shell turns its history off, prints nothing of its own and runs to its end in
    /// every shell installed here. The sudo probe takes no terminal input and is one line with its end marker.
    @Test(.timeLimit(.minutes(5)))
    func firstLineTurnsHistoryOffAndTheSudoProbeIsOneLine() throws {
        let lines = try ActionOutcomeRuntimeTests.run(scenarios: Self.typedScenarios)
        ActionOutcomeRuntimeTests.expect(lines, ["probe lines=1 redirected=true end=true"])
        let first = try #require(lines.first)
        #expect(first.hasPrefix(" unset HISTFILE"))
        let begin = try #require(first.range(of: "__NODEX_BEGIN__"))
        let marker = String(first[begin.lowerBound...].prefix { $0 != "'" })

        let shells = Self.installedShells()
        #expect(!shells.isEmpty)
        for (path, arguments) in shells {
            let result = try Self.runShell(path, arguments + [first + "\nprintf '%s\\n' \"file=${HISTFILE-none}\""])
            #expect(result.output == "\(marker)\nfile=none\n", "\(path)")
            #expect(result.errors.isEmpty, "\(path): \(result.errors)")
        }
        if FileManager.default.isExecutableFile(atPath: "/bin/bash") {
            // An interactive bash records its input; a script has to ask for that.
            let result = try Self.runShell("/bin/bash", ["-c", "set -o history\n\(first)\nset -o | grep '^history'"])
            #expect(result.output.contains("off"), "\(result.output)")
        }
    }
}
