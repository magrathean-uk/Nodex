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
        try await client.primeSudoTicket(on: HostConfig(), password: "pw", passwordIsTyped: true, channel: .ops)
        let received = await shell.received
        print(received[0], terminator: "")
        print(received[1].split(separator: "\n")[0])
        let probe = received.first { $0.contains("sudo -n true") } ?? ""
        let lines = probe.split(separator: "\n").count
        print("probe lines=\(lines) redirected=\(probe.contains("sudo -n true </dev/null;")) end=\(probe.contains("__NODEX_END__"))")
        """#

    /// What a new shell is sent, for the two tests that type it into real shells.
    static let typedLines: Result<[String], any Error> = Result {
        try ActionOutcomeRuntimeTests.run(scenarios: typedScenarios)
    }

    /// `loginShell` is what the account's $SHELL names; `input` is what is typed into the shell.
    static func runShell(
        _ path: String, _ arguments: [String], loginShell: String? = nil, input: String? = nil,
        limit: TimeInterval = 60
    ) throws -> (output: String, errors: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": "/nonexistent", "HISTFILE": "/nonexistent/history",
            "SHELL": loginShell ?? path,
        ]
        let typed = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-typed-\(UUID().uuidString)")
        try Data((input ?? "").utf8).write(to: typed)
        defer { try? FileManager.default.removeItem(at: typed) }
        process.standardInput = try FileHandle(forReadingFrom: typed)
        let result = try SourceHarness.outputs(of: process, within: limit)
        return (result.output, result.errors)
    }

    /// A shell that writes more errors than a pipe holds before its output ends, and one that never ends.
    @Test(.timeLimit(.minutes(5)))
    func aVerboseShellEndsAndAStalledOneIsStopped() throws {
        let verbose = try Self.runShell(
            "/bin/sh", ["-c", "echo first; head -c 300000 /dev/zero | tr '\\0' e >&2; echo last"])
        #expect(verbose.output == "first\nlast\n")
        #expect(verbose.errors == String(repeating: "e", count: 300_000))

        let error = #expect(throws: SourceHarnessError.self) {
            try Self.runShell("/bin/sh", ["-c", "echo out; echo error >&2; sleep 300; echo late"], limit: 2)
        }
        #expect(error?.description.hasSuffix("stopped after 2 seconds without an end\nout\nerror\n") == true)
    }

    static func withoutIDs(_ output: String) -> String {
        output.replacingOccurrences(of: "__NODEX_(BEGIN|END)__[0-9A-F-]+__", with: "$1", options: .regularExpression)
    }

    static func installedShells() -> [(String, [String])] {
        let shells = [
            ("/bin/sh", ["-c"]), ("/bin/bash", ["-c"]), ("/bin/zsh", ["-f", "-c"]), ("/bin/dash", ["-c"]),
            ("/bin/ksh", ["-c"]), ("/bin/busybox", ["ash", "-c"]),
        ]
        return shells.filter { FileManager.default.isExecutableFile(atPath: $0.0) }
    }

    /// fish and csh cannot run what Nodex types, so the first line puts /bin/sh in their place, which reads the
    /// next one. Checked with the real shells where they are installed, and with sh started for a fish account.
    @Test(.timeLimit(.minutes(5)))
    func otherLoginShellsHandOverToSh() throws {
        let handOver = try #require(try Self.typedLines.get().first)
        let shells: [(String, [String], String)] = [
            ("/bin/sh", ["-c"], "/usr/bin/fish"), ("/bin/tcsh", ["-f", "-c"], "/bin/tcsh"),
            ("/bin/csh", ["-f", "-c"], "/bin/csh"), ("/usr/bin/tcsh", ["-f", "-c"], "/usr/bin/tcsh"),
            ("/usr/bin/fish", ["-c"], "/usr/bin/fish"), ("/opt/homebrew/bin/fish", ["-c"], "/opt/homebrew/bin/fish"),
        ]
        for (path, arguments, loginShell) in shells where FileManager.default.isExecutableFile(atPath: path) {
            let result = try Self.runShell(
                path, arguments + [handOver], loginShell: loginShell, input: "_ns=7; echo \"sh=$_ns\"\n")
            #expect(Self.withoutIDs(result.output) == "BEGIN\nEND:0\nsh=7\n", "\(path): \(result.errors)")
        }
    }

    static let pathScenarios = #"""
        let shell = FakeShell { _ in .exit(0, "") }
        let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
        for _ in 0..<3 { _ = try await runner.run(command: "export PATH=$PATH:/opt/added\n:", timeout: 5) }
        _ = try await runner.run(command: "printf 'path=%s\\n' \"$PATH\"", timeout: 5)
        // The setup and the commands, without the first line: what one shell reads in its life.
        for line in await shell.received.dropFirst() { print(line, terminator: "") }
        await runner.close()
        """#

    /// Commands that add folders to PATH run in one shell for hours. Each starts from the same PATH, so the
    /// additions never pile up.
    @Test(.timeLimit(.minutes(5)))
    func pathDoesNotGrowFromCommandToCommand() throws {
        let typed = try ActionOutcomeRuntimeTests.run(scenarios: Self.pathScenarios).joined(separator: "\n")
        #expect(typed.components(separatedBy: "/opt/added").count == 4)
        for (path, arguments) in Self.installedShells() {
            let result = try Self.runShell(path, arguments + [typed])
            #expect(result.output.contains("path=/usr/bin:/bin\n"), "\(path): \(result.output)")
        }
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
                #expect(Self.withoutIDs(result.output) == output, "\(path): \(line)\n\(result.errors)")
            }
        }
    }

    static let sudoScriptScenarios = #"""
        let shell = FakeShell { _ in .exit(0, "") }
        let runner = PTYCommandRunner { PTYShellSession(shell: shell) }
        let script = """
            echo one
            # The account's own check
            if sudo -n true </dev/null >/dev/null 2>&1; then
              echo 'two'
            fi
            (exit 3)
            """
        _ = try await runner.run(command: script, timeout: 5)
        for line in await shell.received where line.contains("sudo") { print(line, terminator: "") }
        await runner.close()
        """#

    /// Sudo with use_pty takes whatever waits in the terminal input. A script of several lines that asks sudo, such
    /// as the capability probe, still runs to its end and reports its status, because the shell has read all of it
    /// before sudo starts.
    @Test(.timeLimit(.minutes(5)))
    func sudoInsideAScriptCannotTakeTheRestOfIt() throws {
        let typed = try ActionOutcomeRuntimeTests.run(scenarios: Self.sudoScriptScenarios).joined(separator: "\n")
        // A stand-in for sudo that empties the terminal input and allows everything.
        let standIn = "exec 3<&0\nsudo() { cat <&3 >/dev/null; }\n"
        for (path, arguments) in Self.installedShells() {
            let result = try Self.runShell(path, arguments.dropLast(), input: standIn + typed + "\n")
            #expect(Self.withoutIDs(result.output) == "BEGIN\none\ntwo\nEND:3\n", "\(path): \(result.errors)")
        }
    }

    /// The app's own capability probe, as one word of `eval`, reaches its last line in every shell, also where the
    /// account may not change PATH.
    @Test(.timeLimit(.minutes(5)))
    func capabilityProbeRunsToItsEndWithAReadonlyPath() throws {
        let script = try CommandFallbackRuntimeTests.script("capabilities")
        try #require(script.contains("sudo -n true"))
        let quoted = "'" + script.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        // Stand-ins, so that the probe starts nothing on this Mac.
        let standIns = "sudo() { return 1; }\ntmux() { return 1; }\ndocker() { return 1; }\npodman() { return 1; }\n"
        for path in ["", "readonly PATH\n"] {
            for (shell, arguments) in Self.installedShells() {
                let result = try Self.runShell(
                    shell, arguments + [standIns + path + "eval \(quoted); printf 'END:%d\\n' \"$?\"\n"])
                #expect(result.output.contains("HAS_SUDO\n"), "\(shell) \(path): \(result.errors)")
                #expect(result.output.hasSuffix("END:0\n"), "\(shell) \(path): \(result.output)\(result.errors)")
            }
        }
    }

    /// The first line typed into a shell only looks at which shell it is, and leaves a POSIX one in place. The next
    /// turns its history off, prints nothing of its own and runs to its end in every shell installed here. The sudo
    /// probe takes no terminal input and is one line with its end marker.
    @Test(.timeLimit(.minutes(5)))
    func firstLineTurnsHistoryOffAndTheSudoProbeIsOneLine() throws {
        let lines = try Self.typedLines.get()
        ActionOutcomeRuntimeTests.expect(lines, ["probe lines=1 redirected=true end=true"])
        try #require(lines.count == 3)
        let handOver = lines[0]
        #expect(handOver.hasPrefix(" unset HISTFILE"))
        let first = lines[1]
        #expect(first.hasPrefix(" unset HISTFILE"))
        let begin = try #require(first.range(of: "__NODEX_BEGIN__"))
        let marker = String(first[begin.lowerBound...].prefix { $0 != "'" })

        let shells = Self.installedShells()
        #expect(!shells.isEmpty)
        for (path, arguments) in shells {
            let look = try Self.runShell(path, arguments + [handOver], input: "echo replaced\n")
            #expect(Self.withoutIDs(look.output) == "BEGIN\nEND:0\n", "\(path)")
            #expect(look.errors.isEmpty, "\(path): \(look.errors)")
            let result = try Self.runShell(path, arguments + [first + "\nprintf '%s\\n' \"file=${HISTFILE-none}\""])
            #expect(result.output == "\(marker)\nfile=none\n", "\(path)")
            #expect(result.errors.isEmpty, "\(path): \(result.errors)")
        }
        if FileManager.default.isExecutableFile(atPath: "/bin/bash") {
            // An interactive bash records its input; a script has to ask for that.
            let result = try Self.runShell("/bin/bash", ["-c", "set -o history\n\(handOver)\n\(first)\nset -o | grep '^history'"])
            #expect(result.output.contains("off"), "\(result.output)")
        }
    }
}
