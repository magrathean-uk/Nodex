import Foundation
import Testing
@testable import NodexLogicChecks

struct SSHRuntimePolicyLogicTests {
    @Test
    func sudoWrapperEscapesSingleQuotesWithoutEmbeddingPasswords() {
        let command = "systemctl restart 'weird service'"
        let wrapped = SSHRuntimePolicyLogic.sudoWrapped(command)

        #expect(wrapped == "sudo -n sh -c 'systemctl restart '\"'\"'weird service'\"'\"''")
        #expect(!wrapped.contains("-S"))
    }

    /// The wrap formula must always produce `sudo -n sh -c '<escaped>'` where
    /// `<escaped>` is the input with every `'` replaced by `'"'"'`. This locks
    /// in the formula across a wide range of shell-special inputs.
    ///
    /// Sacred guarantee per docs/SSH_COMMAND_PIPELINE.md:21 — passwords are
    /// never placed in command text. The `-S` flag (which would read a
    /// password from stdin via the same channel) must NEVER appear; sudo
    /// tickets are primed via a separate PTY interaction.
    @Test
    func sudoWrapperFormulaHoldsAcrossShellSpecialInputs() {
        let inputs: [String] = [
            "echo hello",
            "echo 'single'",
            "echo \"double\"",
            "echo $HOME",
            "echo `cmd`",
            "echo \\backslash",
            "echo with\nnewline",
            "echo 'multi' 'quotes'",
            "echo '''triple'''",
            "ls -la /etc/* | grep -v '\\.bak'",
            "printf '%s\\n' \"$VAR\"",
            "find / -name '*.conf' -exec cat {} \\;",
            "cat /etc/passwd | awk -F: '{print $1}'",
            "tar czf /tmp/x.tgz 'dir with spaces'",
            "for i in 1 2 3; do echo \"$i\"; done",
        ]
        for input in inputs {
            let wrapped = SSHRuntimePolicyLogic.sudoWrapped(input)
            let escapedExpected = input.replacingOccurrences(of: "'", with: "'\"'\"'")
            #expect(
                wrapped == "sudo -n sh -c '\(escapedExpected)'",
                "input=\(input)"
            )
            // Sacred: never inject password via -S. Never anything other
            // than `sudo -n` as the wrapper preamble.
            #expect(wrapped.hasPrefix("sudo -n sh -c '"), "input=\(input)")
            #expect(wrapped.hasSuffix("'"), "input=\(input)")
            #expect(!wrapped.contains(" -S "), "input=\(input)")
            #expect(!wrapped.contains("--password"), "input=\(input)")
            // sudo's `-A` (askpass helper) is similarly forbidden.
            #expect(!wrapped.contains(" -A "), "input=\(input)")
        }
    }

    /// Empty and whitespace-only commands must wrap cleanly without producing
    /// shell-parse errors (e.g. mismatched quotes).
    @Test
    func sudoWrapperHandlesEmptyAndWhitespace() {
        #expect(SSHRuntimePolicyLogic.sudoWrapped("") == "sudo -n sh -c ''")
        #expect(SSHRuntimePolicyLogic.sudoWrapped(" ") == "sudo -n sh -c ' '")
        #expect(SSHRuntimePolicyLogic.sudoWrapped("\t") == "sudo -n sh -c '\t'")
        #expect(SSHRuntimePolicyLogic.sudoWrapped("\n") == "sudo -n sh -c '\n'")
        // Multiline command in single string
        let multiline = "set -e\necho one\necho two"
        let wrappedMultiline = SSHRuntimePolicyLogic.sudoWrapped(multiline)
        #expect(wrappedMultiline == "sudo -n sh -c 'set -e\necho one\necho two'")
    }

    /// The strongest correctness proof: spawn `/bin/sh -c` with the wrapped
    /// command (minus the `sudo -n` prefix) and verify the inner command
    /// produces the expected output. This exercises real shell parsing —
    /// any escape bug surfaces as wrong output or shell-parse error.
    ///
    /// Skips on platforms where Process isn't usable; macOS + Linux supported.
    @Test
    func sudoWrapperRoundTripsThroughRealShell() throws {
        struct Case { let input: String; let expected: String }
        let cases: [Case] = [
            // Plain
            Case(input: "printf hello", expected: "hello"),
            // Single quotes inside the command
            Case(input: "printf 'with quotes'", expected: "with quotes"),
            // Double quotes
            Case(input: "printf \"double quotes\"", expected: "double quotes"),
            // Inside outer ' ', $ is literal — but the input here has
            // its own quoting that still gets re-evaluated
            Case(input: "printf %s '$HOME'", expected: "$HOME"),
            // Backticks similarly literal when inside outer single quotes
            Case(input: "printf %s '`backtick`'", expected: "`backtick`"),
            // Backslashes preserved literally
            Case(input: "printf %s 'a\\b'", expected: "a\\b"),
            // Mixed special chars
            Case(input: "printf %s 'mix$`\"\\!@'", expected: "mix$`\"\\!@"),
            // Nested single quotes (the canonical hard case)
            Case(input: "printf %s 'it'\\''s'", expected: "it's"),
        ]

        for c in cases {
            let wrapped = SSHRuntimePolicyLogic.sudoWrapped(c.input)
            // Strip the `sudo -n ` prefix; rest is `sh -c 'INNER'` which we
            // pass to /bin/sh as a single command line for re-parsing.
            let prefix = "sudo -n "
            #expect(wrapped.hasPrefix(prefix))
            let stripped = String(wrapped.dropFirst(prefix.count))

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", stripped]
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            process.waitUntilExit()

            let outData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: outData, encoding: .utf8) ?? ""
            let err = String(data: errData, encoding: .utf8) ?? ""

            #expect(
                process.terminationStatus == 0,
                "input=\(c.input) exit=\(process.terminationStatus) stderr=\(err)"
            )
            #expect(out == c.expected, "input=\(c.input) got=\(out) want=\(c.expected)")
        }
    }

    /// #7: only a read-only command the runner lost (timeout, closed shell, unreadable status) falls back to
    /// a direct channel. A mutating command never does, and command output never decides it.
    @Test
    func fallbackCoversLostReadOnlyCommandsOnly() {
        let lost: [SSHRuntimeErrorLogic] = [
            .connectionFailed("shell session closed"), .commandFailed("Exit -1: marker __NODEX"), .timeout,
        ]
        for error in lost {
            #expect(SSHRuntimePolicyLogic.outcomeIsUnknown(for: error), "\(error)")
            #expect(SSHRuntimePolicyLogic.shouldFallback(for: error, command: Self.load, readOnly: true), "\(error)")
            #expect(!SSHRuntimePolicyLogic.shouldFallback(for: error, command: Self.load, readOnly: false), "\(error)")
        }
        let reported: [SSHRuntimeErrorLogic] = [
            .commandFailed("printf marker failed"),
            .commandFailed("Exit 1: printf: __nodex_tmp: invalid number"),
            .commandFailed("Exit 2: rsync said exit -1: weird"),
            .connectionFailed("network gone"),
            .authenticationFailed,
            .parseError,
        ]
        for error in reported {
            #expect(!SSHRuntimePolicyLogic.outcomeIsUnknown(for: error), "\(error)")
            #expect(!SSHRuntimePolicyLogic.shouldFallback(for: error, command: Self.load, readOnly: true), "\(error)")
        }
    }

    /// D46: a command the runner never wrote is not sent, not of unknown outcome; only a read-only one may use
    /// the direct channel. A shell that closed after a write is a dropped connection.
    @Test
    func unsentCommandsAreNotOfUnknownOutcome() {
        let notSent = SSHRuntimeErrorLogic.connectionFailed(SSHRuntimePolicyLogic.notSentMessage)
        #expect(SSHRuntimePolicyLogic.wasNotSent(for: notSent))
        #expect(!SSHRuntimePolicyLogic.outcomeIsUnknown(for: notSent))
        #expect(!SSHRuntimePolicyLogic.shellClosedAfterSend(for: notSent))
        #expect(SSHRuntimePolicyLogic.shouldFallback(for: notSent, command: Self.load, readOnly: true))
        #expect(!SSHRuntimePolicyLogic.shouldFallback(for: notSent, command: Self.load, readOnly: false))
        #expect(SSHRuntimePolicyLogic.shellClosedAfterSend(for: .connectionFailed("Shell session closed")))
        #expect(!SSHRuntimePolicyLogic.shellClosedAfterSend(for: .timeout))
        #expect(!SSHRuntimePolicyLogic.wasNotSent(for: .connectionFailed("Shell session closed")))
    }

    static let load = "cat /proc/loadavg"

    /// D48: a command that runs sudo is never re-sent, whatever its caller's read-only flag; nor one with input.
    @Test
    func sudoAndInputCommandsNeverFallBack() {
        let lost: [SSHRuntimeErrorLogic] = [
            .timeout, .commandFailed("Exit -1: "), .connectionFailed("Shell session closed"),
            .connectionFailed(SSHRuntimePolicyLogic.notSentMessage),
        ]
        let sudo = ["sudo -n true", "sudo -n sh -c 'journalctl -n 50'", "journalctl -n 5 | /usr/bin/sudo tee /x"]
        for error in lost {
            for command in sudo {
                #expect(SSHRuntimePolicyLogic.runsSudo(command), "\(command)")
                #expect(!SSHRuntimePolicyLogic.shouldFallback(for: error, command: command, readOnly: true), "\(command)")
            }
            #expect(!SSHRuntimePolicyLogic.shouldFallback(for: error, command: Self.load, readOnly: true, input: "pw"))
            #expect(SSHRuntimePolicyLogic.shouldFallback(for: error, command: Self.load, readOnly: true), "\(error)")
        }
        #expect(!SSHRuntimePolicyLogic.runsSudo("ls /etc/sudoers.d"))
        #expect(!SSHRuntimePolicyLogic.mayResend("sudo -n true", readOnly: true))
        #expect(SSHRuntimePolicyLogic.mayResend(Self.load, readOnly: true, input: ""))
    }

    /// D48: a command lost while its write was unconfirmed, or because Nodex reset the shell, has an unknown
    /// outcome but is not a dropped connection after a confirmed write (no "initiated" for a power action).
    @Test
    func unconfirmedWritesAndLocalResetsAreNotDrops() {
        for message in [SSHRuntimePolicyLogic.writeUnconfirmedMessage, SSHRuntimePolicyLogic.localResetMessage] {
            let error = SSHRuntimeErrorLogic.connectionFailed(message)
            #expect(SSHRuntimePolicyLogic.outcomeIsUnknown(for: error), "\(message)")
            #expect(!SSHRuntimePolicyLogic.shellClosedAfterSend(for: error), "\(message)")
            #expect(!SSHRuntimePolicyLogic.wasNotSent(for: error), "\(message)")
        }
    }

    @Test
    func runnerResetCoversConnectionAndCorruptedShellOnly() {
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .timeout))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .connectionFailed("network gone")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("shell session closed")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Exit 1: normal failure")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .authenticationFailed))
    }

    /// Sacred rule 1 (docs/SSH_COMMAND_PIPELINE.md, line 16):
    /// "Reset shell runners only for timeout, broken shell, and channel
    /// corruption signals. Authentication and parse failures do not retry
    /// silently."
    ///
    /// This test names the rule explicitly so it cannot be loosened by
    /// accident — any change that flips either of these two assertions is a
    /// sacred-rule violation and must be paused per loop discipline.
    @Test
    func runnerResetSacredRuleAuthAndParseNeverReset() {
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .authenticationFailed))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .parseError))
    }

    /// All known shell-corruption markers must trip a reset so the runner
    /// rebuilds against a clean PTY. Lock in case-insensitivity so log-emitted
    /// upper-case variants don't slip past the policy.
    @Test
    func runnerResetCoversAllShellCorruptionMarkers() {
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("exit -1: rc captured")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("__nodex marker missing")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("shell session closed unexpectedly")))
        // Case-insensitive matching — same markers in caps must still reset.
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("EXIT -1")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("__NODEX_STATUS")))
        #expect(SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Shell Session Closed")))
    }

    /// Ordinary command failures, whatever their output says, keep the runner alive. Resetting would
    /// unnecessarily tear down a healthy PTY.
    @Test
    func runnerResetIgnoresOrdinaryCommandFailures() {
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("printf marker failed")))
        // Ordinary script failures do not reset.
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("permission denied")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("command not found")))
        #expect(!SSHRuntimePolicyLogic.shouldResetRunner(for: .commandFailed("Exit 2: rsync error")))
    }

    // MARK: - sudo ticket priming failures (issue #26 item 4, D52, D54)

    /// sudo's own words for a rejected password, an account outside sudoers and a missing sudo are told apart
    /// by the real classifier; a success is nil.
    @Test
    func sudoFailureClassifierTellsTheCausesApart() {
        let classify = SSHRuntimePolicyLogic.classifySudoFailure
        #expect(classify(0, "", false) == nil)
        #expect(classify(1, "Sorry, try again.", false) == .wrongPassword)
        #expect(classify(1, "Sorry, try again.\nSorry, try again.\nsudo: 3 incorrect password attempts", false) == .wrongPassword)
        #expect(classify(1, "sudo: no password was provided\nsudo: 1 incorrect password attempt", false) == .wrongPassword)
        #expect(classify(1, "bob is not in the sudoers file.  This incident will be reported.", false) == .notInSudoers)
        #expect(classify(1, "Sorry, user bob is not allowed to execute 'true' as root on h.", false) == .notInSudoers)
        #expect(classify(127, "sh: sudo: command not found", false) == .unavailable)
        #expect(classify(1, "sudo: not found", false) == .unavailable)
        #expect(classify(1, "sudo: unable to resolve host x", false) == .other)
    }

    /// Not being in sudoers wins over the wrong-password words (sudo only says it after a correct password),
    /// and matching ignores case.
    @Test
    func sudoFailureClassifierOrderAndCase() {
        #expect(SSHRuntimePolicyLogic.classifySudoFailure(
            exitCode: 1, output: "SORRY, TRY AGAIN.\nBob IS NOT IN THE SUDOERS FILE.", timedOut: false) == .notInSudoers)
        #expect(SSHRuntimePolicyLogic.classifySudoFailure(exitCode: 1, output: "sorry, try again", timedOut: false) == .wrongPassword)
    }

    /// A timed-out prime is a wrong password only when its output already shows sudo's rejection; silence is
    /// not, and neither is a success exit code the timeout would have hidden.
    @Test
    func sudoFailureClassifierTimeout() {
        #expect(SSHRuntimePolicyLogic.classifySudoFailure(exitCode: -1, output: "Sorry, try again.", timedOut: true) == .wrongPassword)
        #expect(SSHRuntimePolicyLogic.classifySudoFailure(exitCode: -1, output: "", timedOut: true) == .other)
        #expect(SSHRuntimePolicyLogic.classifySudoFailure(exitCode: 0, output: "", timedOut: true) == .other)
    }

    /// The priming command feeds sudo exactly one line (head reads it from the PTY and exits), so a rejected
    /// password ends at once; the password is never in the command text or an argument, and sudo's messages are
    /// untranslated.
    @Test
    func sudoPrimeCommandFeedsOneLine() {
        let command = SSHRuntimePolicyLogic.sudoPrimeCommand
        #expect(command.contains("{ head -n 1 || :; } | LC_ALL=C sudo -S -p '' -v"))
        // No shell variable or argument carries the password; echo is turned off and the tty restored.
        #expect(!command.contains("read "))
        #expect(!command.contains("printf"))
        #expect(command.contains("stty -echo"))
        #expect(command.contains("stty \"$_nodex_st\""))
        #expect(command.contains("(exit $_nodex_rc)"))
        #expect(!command.contains("\n"))
    }

    /// Runs the real priming command in a real shell against a fake `sudo` that exits at once (a passwordless
    /// sudo after a denied probe): head then writes into a closed pipe and dies of SIGPIPE, which pipefail
    /// would report as 141 instead of sudo's own status.
    private static func runPrime(shell: String, pipefail: Bool, sudoStatus: Int) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-prime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sudo = dir.appendingPathComponent("sudo")
        try "#!/bin/sh\nexit \(sudoStatus)\n".write(to: sudo, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sudo.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        let prefix = pipefail ? "set -o pipefail; " : ""
        process.arguments = ["-c", prefix + SSHRuntimePolicyLogic.sudoPrimeCommand + "; echo status=$?"]
        process.environment = ["PATH": dir.path + ":/usr/bin:/bin"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        Thread.sleep(forTimeInterval: 0.4)  // sudo has long exited when the line arrives
        stdin.fileHandleForWriting.write(Data("dummy\n".utf8))
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        return String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test(arguments: ["/bin/bash", "/bin/zsh"])
    func sudoPrimeKeepsSudoStatusUnderPipefail(shell: String) throws {
        #expect(try Self.runPrime(shell: shell, pipefail: true, sudoStatus: 0) == "status=0")
        #expect(try Self.runPrime(shell: shell, pipefail: true, sudoStatus: 1) == "status=1")
        #expect(try Self.runPrime(shell: shell, pipefail: false, sudoStatus: 0) == "status=0")
    }

    @Test
    func sudoPrimeKeepsSudoStatusInDash() throws {
        #expect(try Self.runPrime(shell: "/bin/dash", pipefail: false, sudoStatus: 0) == "status=0")
        #expect(try Self.runPrime(shell: "/bin/dash", pipefail: false, sudoStatus: 1) == "status=1")
    }
}
