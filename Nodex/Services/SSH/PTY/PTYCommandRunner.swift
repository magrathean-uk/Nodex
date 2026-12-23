import Foundation
import NodexCore

private let maxOutputSize = 10 * 1024 * 1024  // 10 MB

struct PTYCommandResult {
    let output: String
    let exitCode: Int
    /// Set only for a command that was sent input: the output before that input was stripped from it. Only
    /// SudoSession.prime reads it, to classify sudo's own words; nothing shown or stored uses it.
    var unstrippedOutput: String? = nil
}

actor PTYCommandRunner {
    private struct PendingCommand {
        let id: String
        let command: String
        let timeout: TimeInterval
        let input: String?
        /// Nil only for the runner's own setup command.
        let continuation: CheckedContinuation<PTYCommandResult, Error>?
    }

    /// What a command still queued, never written, fails with when the shell closes (D46).
    private static let notSent = SSHError.connectionFailed(SSHRuntimePolicyLogic.notSentMessage)

    /// What the commands waiting behind the setup fail with when the shell never answers it. The "Not sent:"
    /// prefix marks them as never written, so a read-only one may use a direct channel instead.
    private static let shellNotReady = SSHError.connectionFailed(
        "Not sent: the shell on the server did not become ready; nothing ran.")

    private let setupTimeout: TimeInterval
    private let openSession: () async throws -> PTYShellSession
    private let setupCommand = "set +e; stty -echo 2>/dev/null; set +v +x 2>/dev/null; set +o verbose +o xtrace 2>/dev/null; unsetopt verbose xtrace 2>/dev/null; export PS1=''; export PS2=''; export PROMPT=''; export RPROMPT=''; export PROMPT_COMMAND=''; export TERM=xterm-256color"

    /// Starts the first line typed into a new shell, so the shell saves none of the runner's lines and leaves the
    /// user's history file alone. The leading space keeps that line out where the shell ignores such lines. Only
    /// bash gets `set +o history`: dash and ash drop the rest of the line on an option they do not know.
    private let historyOff =
        " unset HISTFILE 2>/dev/null; [ -n \"${BASH_VERSION-}\" ] && { set +o history; history -c; } 2>/dev/null; "

    private var session: PTYShellSession?
    private var sessionTask: Task<PTYShellSession, Error>?
    private var sessionAttemptID: UUID?
    private var outputTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    private var queue: [PendingCommand] = []
    private var active: PendingCommand?
    /// The command whose write the session confirmed: only its loss to a closing connection is a drop after
    /// the command reached the server (D48).
    private var writtenID: String?
    private var needsSetup = false

    private var buffer = ""
    private var utf8Decoder = IncrementalUTF8Decoder()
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

    func close() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputTask?.cancel()
        outputTask = nil
        sessionTask?.cancel()
        sessionTask = nil
        sessionAttemptID = nil
        failQueue(error: SSHError.connectionFailed(SSHRuntimePolicyLogic.localResetMessage), queued: Self.notSent)
        collecting = false
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        utf8Decoder.reset()
        let oldSession = session
        session = nil
        if let oldSession {
            await oldSession.close()
        }
    }

    private func ensureSession() async throws {
        guard session == nil else { return }
        if let sessionTask, let sessionAttemptID {
            try await finishSessionAttempt(sessionTask, attemptID: sessionAttemptID)
            return
        }

        let attemptID = UUID()
        let task = Task { try await openSession() }
        sessionTask = task
        sessionAttemptID = attemptID
        try await finishSessionAttempt(task, attemptID: attemptID)
    }

    private func finishSessionAttempt(
        _ task: Task<PTYShellSession, Error>,
        attemptID: UUID
    ) async throws {
        do {
            let newSession = try await task.value
            if let session, session === newSession {
                return
            }
            guard sessionAttemptID == attemptID else {
                await newSession.close()
                throw CancellationError()
            }
            sessionTask = nil
            sessionAttemptID = nil
            if session == nil {
                session = newSession
                needsSetup = true
                startOutputTask(session: newSession)
            } else {
                await newSession.close()
            }
        } catch {
            if sessionAttemptID == attemptID {
                sessionTask = nil
                sessionAttemptID = nil
            }
            throw error
        }
    }

    private func startOutputTask(session: PTYShellSession) {
        outputTask = Task {
            for await chunk in session.output {
                await handleOutput(chunk, from: session)
            }
            await handleSessionClosed(session)
        }
    }

    private func enqueue(_ pending: PendingCommand) {
        if needsSetup {
            needsSetup = false
            let setup = PendingCommand(
                id: UUID().uuidString,
                command: setupCommand,
                timeout: setupTimeout,
                input: nil,
                continuation: nil
            )
            queue.insert(setup, at: 0)
        }
        queue.append(pending)
        Task { await startNextIfIdle() }
    }

    private func startNextIfIdle() async {
        guard active == nil, !queue.isEmpty else { return }
        if session == nil {
            do {
                try await ensureSession()
            } catch {
                failQueue(error: error)
                return
            }
        }
        guard active == nil, !queue.isEmpty else { return }
        if needsSetup {
            needsSetup = false
            let setup = PendingCommand(
                id: UUID().uuidString,
                command: setupCommand,
                timeout: setupTimeout,
                input: nil,
                continuation: nil
            )
            queue.insert(setup, at: 0)
        }
        guard let session else { return }
        let next = queue.removeFirst()
        active = next
        collecting = false
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""

        let wrapped = (next.continuation == nil ? historyOff : "")
            + wrap(command: next.command, id: next.id, expectsInput: next.input != nil)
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

        timeoutTask?.cancel()
        timeoutTask = Task {
            let delay = UInt64(max(next.timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            await handleTimeout(expectedID: next.id)
        }
    }

    private func handleTimeout(expectedID: String) async {
        guard let active, active.id == expectedID else { return }
        if let timedOutSession = session {
            try? await timedOutSession.send("\u{03}")
            guard self.active?.id == expectedID, self.session === timedOutSession else { return }
        }
        finishActive(result: .failure(SSHError.timeout), startNext: false)
        // Another shell would most likely stall the same way: fail the waiting commands, do not retry for ever.
        if active.continuation == nil { failQueue(error: Self.shellNotReady) }
        await resetSession()
        await startNextIfIdle()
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
        finishActive(result: .failure(SSHError.connectionFailed(
            written ? "Shell session closed" : SSHRuntimePolicyLogic.writeUnconfirmedMessage)))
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
        sessionTask?.cancel()
        sessionTask = nil
        sessionAttemptID = nil
        collecting = false
        active = nil
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        utf8Decoder.reset()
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
                if let newlineRange = afterToken.range(of: "\n") {
                    let statusRaw = String(afterToken[..<newlineRange.lowerBound])
                    let status = parseExitStatus(statusRaw)
                    buffer = String(afterToken[newlineRange.upperBound...])
                    var output = stripShellControls(activeOutputBuffer.result().text)
                    var unstripped: String?
                    // The terminal may have echoed the typed-ahead input (a password) into the output: only the
                    // sudo prime's classifier ever sees it unstripped (unstrippedOutput).
                    if let input = active.input, !input.isEmpty {
                        unstripped = output
                        output = output.replacingOccurrences(of: input, with: "")
                    }
                    finishActive(result: .success(
                        PTYCommandResult(output: output, exitCode: status, unstrippedOutput: unstripped)))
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
        let quiet = "set +x +v 2>/dev/null; set +o xtrace +o verbose 2>/dev/null; unsetopt xtrace verbose 2>/dev/null"
        if expectsInput || (SSHRuntimePolicyLogic.runsSudo(command) && !command.contains("\n")) {
            // Sudo may consume queued PTY input. Keep its command and status
            // marker on one shell line; for ticket priming, the next line is
            // then the password rather than another part of our wrapper.
            // A command ending in `;` or `&` cannot be followed by our `;`, and a comment would swallow the
            // marker: eval takes such a command as one quoted word.
            let last = command.last(where: { !$0.isWhitespace })
            let needsEval = last == ";" || last == "&" || command.contains("#")
            let step = needsEval ? "eval \(TmuxWorkspacePolicyLogic.shellQuoted(command))" : command
            return "\(quiet); printf '%s\\n' '\(begin)'; \(step); _ns=$?; printf '%s:%d\\n' '\(end)' \"$_ns\""
        }
        return "\(quiet); printf '%s\\n' '\(begin)'\n\(command)\n_ns=$?\nprintf '%s:%d\\n' '\(end)' \"$_ns\""
    }

    private func decode(_ bytes: [UInt8]) -> String {
        let text = utf8Decoder.decode(bytes)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.replacingOccurrences(of: "\r", with: "\n")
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
