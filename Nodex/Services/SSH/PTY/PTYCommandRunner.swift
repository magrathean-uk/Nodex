import Foundation
import NodexCore

private let maxOutputSize = 10 * 1024 * 1024  // 10 MB

struct PTYCommandResult {
    let output: String
    let exitCode: Int
}

actor PTYCommandRunner {
    private struct PendingCommand {
        let id: String
        let command: String
        let timeout: TimeInterval
        let input: String?
        let continuation: CheckedContinuation<PTYCommandResult, Error>?
    }

    private let openSession: () async throws -> PTYShellSession
    private let setupCommand = "set +e; stty -echo 2>/dev/null; set +v +x 2>/dev/null; set +o verbose +o xtrace 2>/dev/null; unsetopt verbose xtrace 2>/dev/null; export PS1=''; export PS2=''; export PROMPT=''; export RPROMPT=''; export PROMPT_COMMAND=''; export TERM=xterm-256color"

    private var session: PTYShellSession?
    private var outputTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    private var queue: [PendingCommand] = []
    private var active: PendingCommand?
    private var needsSetup = false

    private var buffer = ""
    private var collecting = false
    private var activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)

    init(openSession: @escaping () async throws -> PTYShellSession) {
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
        return try await withCheckedThrowingContinuation { continuation in
            let pending = PendingCommand(
                id: UUID().uuidString,
                command: command,
                timeout: timeout,
                input: input,
                continuation: continuation
            )
            enqueue(pending)
        }
    }

    func close() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputTask?.cancel()
        outputTask = nil
        queue.removeAll()
        active = nil
        collecting = false
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        if let session {
            await session.close()
        }
        session = nil
    }

    private func ensureSession() async throws {
        guard session == nil else { return }
        let newSession = try await openSession()
        session = newSession
        needsSetup = true
        startOutputTask(session: newSession)
    }

    private func startOutputTask(session: PTYShellSession) {
        outputTask = Task {
            for await chunk in session.output {
                await handleOutput(chunk)
            }
            await handleSessionClosed()
        }
    }

    private func enqueue(_ pending: PendingCommand) {
        if needsSetup {
            needsSetup = false
            let setup = PendingCommand(
                id: UUID().uuidString,
                command: setupCommand,
                timeout: 5,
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
        if needsSetup {
            needsSetup = false
            let setup = PendingCommand(
                id: UUID().uuidString,
                command: setupCommand,
                timeout: 5,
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

        let wrapped = wrap(command: next.command, id: next.id)
        do {
            try await session.send(wrapped + "\n")
            if let input = next.input, !input.isEmpty {
                try await session.send(input + "\n")
            }
        } catch {
            finishActive(result: .failure(error))
            return
        }

        timeoutTask?.cancel()
        timeoutTask = Task {
            let delay = UInt64(max(next.timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            await handleTimeout(expectedID: next.id)
        }
    }

    private func handleTimeout(expectedID: String) async {
        guard let active, active.id == expectedID else { return }
        if let session {
            try? await session.send("\u{03}")
        }
        finishActive(result: .failure(SSHError.timeout))
        await resetSession()
    }

    private func handleSessionClosed() async {
        finishActive(result: .failure(SSHError.connectionFailed("Shell session closed")))
        for pending in queue {
            pending.continuation?.resume(throwing: SSHError.connectionFailed("Shell session closed"))
        }
        queue.removeAll()
        await resetSession()
    }

    private func resetSession() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputTask?.cancel()
        outputTask = nil
        collecting = false
        active = nil
        activeOutputBuffer = BoundedOutputBuffer(maxBytes: maxOutputSize)
        buffer = ""
        needsSetup = true
        if let session {
            await session.close()
        }
        session = nil
    }

    private func failQueue(error: Error) {
        let pending = active
        active = nil
        pending?.continuation?.resume(throwing: error)
        for item in queue {
            item.continuation?.resume(throwing: error)
        }
        queue.removeAll()
    }

    private func handleOutput(_ bytes: [UInt8]) async {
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
                    let output = activeOutputBuffer.result().text
                    finishActive(result: .success(PTYCommandResult(output: output, exitCode: status)))
                } else {
                    buffer = String(buffer[range.lowerBound...])
                }
            } else {
                buffer = flushOutputKeepingToken(buffer, token: endToken)
            }
        }
    }

    private func finishActive(result: Result<PTYCommandResult, Error>) {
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

        Task { await startNextIfIdle() }
    }

    private func wrap(command: String, id: String) -> String {
        let begin = "__NODEX_BEGIN__\(id)__"
        let end = "__NODEX_END__\(id)__"
        let quiet = "set +x +v 2>/dev/null; set +o xtrace +o verbose 2>/dev/null; unsetopt xtrace verbose 2>/dev/null"
        return "\(quiet); printf '%s\\n' '\(begin)'; \(command); _ns=$?; printf '%s:%d\\n' '\(end)' \"$_ns\""
    }

    private func decode(_ bytes: [UInt8]) -> String {
        let text = String(decoding: bytes, as: UTF8.self)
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
}
