import Foundation
import NodexCore

private let maxOutputSize = 10 * 1024 * 1024  // 10 MB

struct PTYCommandResult {
    let output: String
    let exitCode: Int
    /// Set only for a command that was sent input: the output before that input was stripped from it. Only
    /// SudoSession.unlock reads it, to classify sudo's own words; nothing shown or stored uses it.
    var unstrippedOutput: String? = nil
}

actor PTYCommandRunner {
    private struct PendingCommand {
        let id: String
        let command: String
        let timeout: TimeInterval
        let input: String?
        /// Nil only for the runner's own commands: the hand-over to a POSIX shell and the setup.
        let continuation: CheckedContinuation<PTYCommandResult, Error>?
        var isHandOver = false
    }

    /// One attempt to open the shell, shared by every command that arrives meanwhile.
    private struct SessionAttempt {
        let id = UUID()
        let task: Task<PTYShellSession, Error>
        var waiting = 0
    }

    /// What a command still queued, never written, fails with when the shell closes (D46).
    private static let notSent = SSHError.connectionFailed(SSHRuntimePolicyLogic.notSentMessage)

    /// What the commands waiting behind the setup fail with when the shell never answers it. The "Not sent:"
    /// prefix marks them as never written, so a read-only one may use a direct channel instead.
    private static let shellNotReady = SSHError.connectionFailed(
        "Not sent: the shell on the server did not become ready; nothing ran.")

    private let setupTimeout: TimeInterval
    private let openSession: () async throws -> PTYShellSession
    private let setupCommand = "set +e; stty -echo 2>/dev/null; set +v +x 2>/dev/null; set +o verbose +o xtrace 2>/dev/null; unsetopt verbose xtrace 2>/dev/null; export PS1=''; export PS2=''; export PROMPT=''; export RPROMPT=''; export PROMPT_COMMAND=''; export TERM=xterm-256color; _nodex_path=$PATH"

    /// Starts the setup, so the shell saves none of the runner's lines and leaves the user's history file alone.
    /// The leading space keeps that line out where the shell ignores such lines. Only
    /// bash gets `set +o history`: dash and ash drop the rest of the line on an option they do not know.
    private let historyOff =
        " unset HISTFILE 2>/dev/null; [ -n \"${BASH_VERSION-}\" ] && { set +o history; history -c; } 2>/dev/null; "

    private var session: PTYShellSession?
    private var sessionAttempt: SessionAttempt?
    private var outputTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    private var queue: [PendingCommand] = []
    private var active: PendingCommand?
    /// The command whose write the session confirmed: only its loss to a closing connection is a drop after
    /// the command reached the server (D48).
    private var writtenID: String?
    private var needsSetup = false
    /// No new command comes: the shell closes once those already here have finished.
    private var isRetired = false

    /// From the write of a command to its begin marker, for the last command: the network and the shell's
    /// answer, without the wait behind other commands or the command's own run time.
    private(set) var lastRoundTrip: TimeInterval?
    private var sentAt: SuspendingClock.Instant?

    private var buffer = ""
    private var utf8Decoder = IncrementalUTF8Decoder()
    private var lineEndings = TerminalLineEndings()
    private var collecting = false
    private var activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)

    init(setupTimeout: TimeInterval = 15, openSession: @escaping () async throws -> PTYShellSession) {
        self.setupTimeout = setupTimeout
        self.openSession = openSession
    }

    func run(command: String, timeout: TimeInterval) async throws -> String {
        let result = try await runWithStatus(command: command, timeout: timeout)
        if result.exitCode != 0 {
            throw SSHError.commandFailed("Exit \(result.exitCode): \(result.output)")
        }
        return result.output
    }

    func runWithStatus(
        command: String,
        timeout: TimeInterval,
        input: String? = nil
    ) async throws -> PTYCommandResult {
        try await ensureSession()
        try Task.checkCancellation()
        let id = UUID().uuidString
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let pending = PendingCommand(
                    id: id,
                    command: command,
                    timeout: timeout,
                    input: input,
                    continuation: continuation
                )
                enqueue(pending)
            }
        } onCancel: {
            Task { await self.cancel(commandID: id) }
        }
    }

    /// Opens the shell and types its setup, so that the first command does not wait for either.
    func prepare() async throws {
        try await ensureSession()
        insertSetupIfNeeded()
        await startNextIfIdle()
    }

    /// Makes sudo ask for the password again on this shell, after the commands already here. Without an open shell
    /// there is no ticket, and none is opened for this.
    func endSudoTicket() async {
        guard session != nil, !isRetired else { return }
        _ = try? await runWithStatus(command: "sudo -k </dev/null", timeout: 5)
    }

    /// Closes the shell after the commands that still use it: one of them may be a change on the server, which
    /// must not lose its result because another command failed.
    func retire() async {
        isRetired = true
        if active == nil, queue.isEmpty, sessionAttempt == nil { await close() }
    }

    /// Retired, and its shell is closed.
    var isFinished: Bool {
        isRetired && active == nil && queue.isEmpty && session == nil && sessionAttempt == nil
    }

    func close() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputTask?.cancel()
        outputTask = nil
        sessionAttempt?.task.cancel()
        sessionAttempt = nil
        failQueue(error: SSHError.connectionFailed(SSHRuntimePolicyLogic.localResetMessage), queued: Self.notSent)
        collecting = false
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        utf8Decoder.reset()
        lineEndings.reset()
        let oldSession = session
        session = nil
        if let oldSession {
            await oldSession.close()
        }
    }

    private func ensureSession() async throws {
        guard session == nil else { return }
        var attempt: SessionAttempt
        if let sessionAttempt {
            attempt = sessionAttempt
        } else {
            let task = Task { try await openSession() }
            attempt = SessionAttempt(task: task)
        }
        attempt.waiting += 1
        sessionAttempt = attempt
        try await finishSessionAttempt(attempt)
    }

    private func finishSessionAttempt(_ attempt: SessionAttempt) async throws {
        let attemptID = attempt.id
        do {
            let newSession = try await withTaskCancellationHandler {
                try await attempt.task.value
            } onCancel: {
                Task { await self.leaveSessionAttempt(attemptID) }
            }
            if let session, session === newSession {
                return
            }
            guard sessionAttempt?.id == attemptID else {
                await newSession.close()
                throw CancellationError()
            }
            sessionAttempt = nil
            if session == nil {
                session = newSession
                needsSetup = true
                startOutputTask(session: newSession)
            } else {
                await newSession.close()
            }
        } catch {
            if sessionAttempt?.id == attemptID {
                sessionAttempt = nil
            }
            throw error
        }
    }

    /// A cancelled caller stops waiting for the shell; the last one ends the attempt.
    private func leaveSessionAttempt(_ attemptID: UUID) {
        guard let attempt = sessionAttempt, attempt.id == attemptID else { return }
        guard attempt.waiting <= 1 else {
            sessionAttempt?.waiting -= 1
            return
        }
        sessionAttempt = nil
        attempt.task.cancel()
    }

    private func startOutputTask(session: PTYShellSession) {
        outputTask = Task {
            for await chunk in session.output {
                await handleOutput(chunk, from: session)
                session.didRead(chunk)
            }
            await handleSessionClosed(session)
        }
    }

    private func enqueue(_ pending: PendingCommand) {
        insertSetupIfNeeded()
        queue.append(pending)
        Task { await startNextIfIdle() }
    }

    private func insertSetupIfNeeded() {
        guard needsSetup else { return }
        needsSetup = false
        let handOver = PendingCommand(
            id: UUID().uuidString, command: "", timeout: setupTimeout, input: nil, continuation: nil, isHandOver: true)
        let setup = PendingCommand(
            id: UUID().uuidString, command: setupCommand, timeout: setupTimeout, input: nil, continuation: nil)
        queue.insert(contentsOf: [handOver, setup], at: 0)
    }

    private func startNextIfIdle() async {
        guard active == nil else { return }
        guard !queue.isEmpty else {
            if isRetired, sessionAttempt == nil { await close() }
            return
        }
        if session == nil {
            do {
                try await ensureSession()
            } catch {
                failQueue(error: error)
                return
            }
        }
        guard active == nil, !queue.isEmpty else { return }
        guard let session else { return }
        insertSetupIfNeeded()
        let next = queue.removeFirst()
        active = next
        collecting = false
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""

        let wrapped = next.isHandOver
            ? LoginShellPolicy.handOverLine(begin: "__NODEX_BEGIN__\(next.id)__", end: "__NODEX_END__\(next.id)__")
            : (next.continuation == nil ? historyOff : "")
                + wrap(command: next.command, id: next.id, expectsInput: next.input != nil)
        // Started before the write: on a connection that takes no more data the write itself never ends.
        timeoutTask?.cancel()
        timeoutTask = Task {
            let delay = UInt64(max(next.timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            await handleTimeout(expectedID: next.id)
        }
        sentAt = next.continuation == nil ? nil : SuspendingClock().now
        do {
            try await session.send(wrapped + "\n")
            guard active?.id == next.id, self.session === session else { return }
            // An empty input is still one line (the newline), so a command reading a line returns.
            if let input = next.input {
                try await session.send(input + "\n")
            }
        } catch {
            guard active?.id == next.id, self.session === session else { return }
            finishActive(result: .failure(error))
            return
        }

        guard active?.id == next.id, self.session === session else { return }
        writtenID = next.id
    }

    private func handleTimeout(expectedID: String) async {
        guard let active, active.id == expectedID else { return }
        if let timedOutSession = session, writtenID == expectedID {
            try? await timedOutSession.send("\u{03}")
            guard self.active?.id == expectedID, self.session === timedOutSession else { return }
        }
        finishActive(result: .failure(SSHError.timeout), startNext: false)
        // Another shell would most likely stall the same way: fail the waiting commands, do not retry for ever.
        if active.continuation == nil { failQueue(error: Self.shellNotReady) }
        await resetSession()
        // In a task of its own: this one is the timer that `finishActive` has just cancelled, and a cancelled
        // task would give up the new shell that the next command waits for.
        Task { await startNextIfIdle() }
    }

    private func cancel(commandID: String) async {
        if let active, active.id == commandID {
            finishActive(result: .failure(CancellationError()), startNext: false)
            await resetSession()
            await startNextIfIdle()
            return
        }

        guard let index = queue.firstIndex(where: { $0.id == commandID }) else { return }
        let pending = queue.remove(at: index)
        pending.continuation?.resume(throwing: CancellationError())
    }

    private func handleSessionClosed(_ closedSession: PTYShellSession) async {
        guard let session, session === closedSession else { return }
        let written = active.map { $0.id == writtenID } ?? false
        let closed = closedSession.wasEndedByNodex ? SSHRuntimePolicyLogic.localResetMessage : "Shell session closed"
        finishActive(result: .failure(SSHError.connectionFailed(
            written ? closed : SSHRuntimePolicyLogic.writeUnconfirmedMessage)))
        for pending in queue {
            pending.continuation?.resume(throwing: Self.notSent)
        }
        queue.removeAll()
        await resetSession()
    }

    private func resetSession() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputTask?.cancel()
        outputTask = nil
        sessionAttempt?.task.cancel()
        sessionAttempt = nil
        collecting = false
        active = nil
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        utf8Decoder.reset()
        lineEndings.reset()
        needsSetup = true
        let oldSession = session
        session = nil
        if let oldSession {
            await oldSession.close()
        }
    }

    /// Fails the command in flight with `error`, and the queued ones (never written) with `queued` if given.
    private func failQueue(error: Error, queued queuedError: Error? = nil) {
        let pending = active
        active = nil
        pending?.continuation?.resume(throwing: error)
        for item in queue {
            item.continuation?.resume(throwing: queuedError ?? error)
        }
        queue.removeAll()
    }

    private func handleOutput(_ bytes: [UInt8], from sourceSession: PTYShellSession) async {
        guard let session, session === sourceSession else { return }
        guard let active else {
            buffer = trimBuffer(buffer + decode(bytes))
            return
        }

        buffer += decode(bytes)

        let beginToken = "__NODEX_BEGIN__\(active.id)__"
        let endToken = "__NODEX_END__\(active.id)__:"

        if !collecting {
            if let range = buffer.range(of: beginToken) {
                buffer = String(buffer[range.upperBound...])
                if buffer.hasPrefix("\n") {
                    buffer.removeFirst()
                }
                collecting = true
                if let sentAt {
                    lastRoundTrip = sentAt.duration(to: SuspendingClock().now) / Duration.seconds(1)
                }
            } else {
                buffer = trimBufferKeepingToken(buffer, token: beginToken)
                return
            }
        }

        if collecting {
            if let range = buffer.range(of: endToken) {
                let outputPart = String(buffer[..<range.lowerBound])
                activeOutputBuffer.append(Array(outputPart.utf8))
                let afterToken = buffer[range.upperBound...]
                let newlineRange = afterToken.range(of: "\n")
                // The status is a short number. A line that goes on without an end is no answer, and is not kept.
                if newlineRange != nil || afterToken.utf8.count > 64 {
                    let status = newlineRange.map { parseExitStatus(String(afterToken[..<$0.lowerBound])) } ?? -1
                    buffer = newlineRange.map { String(afterToken[$0.upperBound...]) } ?? ""
                    var output = stripShellControls(activeOutputBuffer.result().text)
                    var unstripped: String?
                    // The terminal may have echoed the typed-ahead input (a password) into the output: only the
                    // sudo prime's classifier ever sees it unstripped (unstrippedOutput).
                    if let input = active.input, !input.isEmpty {
                        unstripped = output
                        output = output.replacingOccurrences(of: input, with: "")
                    }
                    let result = PTYCommandResult(output: output, exitCode: status, unstrippedOutput: unstripped)
                    guard newlineRange == nil else { return finishActive(result: .success(result)) }
                    // The rest of that line is still to come and would land in the output of the next command, so
                    // the shell closes and the waiting commands get a new one, as after a timeout.
                    finishActive(result: .success(result), startNext: false)
                    if active.continuation == nil { failQueue(error: Self.shellNotReady) }
                    await resetSession()
                    // In a task of its own: `resetSession` has just cancelled this one, which reads the old shell.
                    Task { await startNextIfIdle() }
                } else {
                    buffer = String(buffer[range.lowerBound...])
                }
            } else {
                buffer = flushOutputKeepingToken(buffer, token: endToken)
            }
        }
    }

    private func finishActive(
        result: Result<PTYCommandResult, Error>,
        startNext: Bool = true
    ) {
        timeoutTask?.cancel()
        timeoutTask = nil
        let pending = active
        active = nil
        collecting = false

        switch result {
        case .success(let result):
            pending?.continuation?.resume(returning: result)
        case .failure(let error):
            pending?.continuation?.resume(throwing: error)
        }

        if startNext {
            Task { await startNextIfIdle() }
        }
    }

    private func wrap(command: String, id: String, expectsInput: Bool = false) -> String {
        let begin = "__NODEX_BEGIN__\(id)__"
        let end = "__NODEX_END__\(id)__"
        // Many commands add system folders to PATH. Each starts from the path of the setup: in one long-lived shell
        // the additions would pile up until the server refuses to start a program with so large an environment.
        // Tried in a subshell first: where PATH is readonly, as in a restricted shell, the assignment itself would
        // end the line, and the begin marker after it would never come.
        let quiet = "set +x +v 2>/dev/null; set +o xtrace +o verbose 2>/dev/null; unsetopt xtrace verbose 2>/dev/null; (PATH=$PATH) 2>/dev/null && PATH=${_nodex_path:-$PATH}"
        if expectsInput || SSHRuntimePolicyLogic.runsSudo(command) {
            // Sudo with use_pty, its default since 1.9.14, reads the whole terminal input, even with its own input
            // from /dev/null. So the shell must have read the command and the status marker before sudo starts;
            // for ticket priming, the next line is then the password rather than another part of our wrapper.
            // A command ending in `;` or `&` cannot be followed by our `;`, a comment would swallow the marker, and
            // a script of several lines would be read line by line: eval takes such a command as one quoted word.
            let last = command.last(where: { !$0.isWhitespace })
            let needsEval = last == ";" || last == "&" || command.contains("#") || command.contains("\n")
            let step = needsEval ? "eval \(TmuxWorkspacePolicyLogic.shellQuoted(command))" : command
            return "\(quiet); printf '%s\\n' '\(begin)'; \(step); _ns=$?; printf '%s:%d\\n' '\(end)' \"$_ns\""
        }
        return "\(quiet); printf '%s\\n' '\(begin)'\n\(command)\n_ns=$?\nprintf '%s:%d\\n' '\(end)' \"$_ns\""
    }

    private func decode(_ bytes: [UInt8]) -> String {
        lineEndings.normalize(utf8Decoder.decode(bytes))
    }

    private let bufferLimit = 65536

    private func trimBuffer(_ text: String) -> String {
        if text.count <= bufferLimit { return text }
        return String(text.suffix(bufferLimit))
    }

    private func trimBufferKeepingToken(_ text: String, token: String) -> String {
        let limit = max(token.count, bufferLimit)
        if text.count <= limit { return text }
        return String(text.suffix(limit))
    }

    private func flushOutputKeepingToken(_ text: String, token: String) -> String {
        let keep = max(1, token.count)
        guard text.count > keep else { return text }
        let cutIndex = text.index(text.endIndex, offsetBy: -keep)
        activeOutputBuffer.append(Array(String(text[..<cutIndex]).utf8))
        return String(text[cutIndex...])
    }

    private func parseExitStatus(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = trimmed.prefix { $0 == "-" || $0.isNumber }
        return Int(number) ?? -1
    }

    private func stripShellControls(_ text: String) -> String {
        // Fedora's shell integration emits OSC 3008 sequences around commands,
        // including immediately before section markers and JSON output.
        let withoutIntegration = text.replacingOccurrences(
            of: "\u{1B}\\]3008;[^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)",
            with: "",
            options: .regularExpression
        )
        return withoutIntegration
            .replacingOccurrences(of: "\u{1B}[?2004h", with: "")
            .replacingOccurrences(of: "\u{1B}[?2004l", with: "")
    }
}
