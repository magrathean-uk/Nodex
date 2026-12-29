import Foundation
import NodexCore
import os.log

private let sshLog = Logger.ssh

/// One connect attempt's diagnostic lines: they go to its own log only (D74, issue #26 item 5).
struct SSHDiagnosticAttempt: Sendable {
    /// nil: the system log only, no server's lines.
    fileprivate let server: String?
    fileprivate let id = UUID()

    static let unscoped = SSHDiagnosticAttempt(server: nil)

    func log(_ msg: String) {
        SSHDiagnosticLog.shared.log(msg, attempt: self)
    }

    /// The connect is over, whatever its result. Its lines stay until the next connect to this server begins.
    func finish() {
        SSHDiagnosticLog.shared.finish(self)
    }
}

/// Thread-safe collector for SSH diagnostic messages, kept per connect attempt so that none wipes another's or mixes
/// into it (D74): not the connect of another server, and not a second one to the same server, which the connection
/// test of a saved server and its live session can be. The attempts are found by server (user@host:port).
/// Captured messages are included in error output so the user can see exactly where auth failed.
final class SSHDiagnosticLog: @unchecked Sendable {
    static let shared = SSHDiagnosticLog()
    private static let maxMessages = 1000

    /// The attempt that code without one of its own (the host-key trust adapter) logs to.
    @TaskLocal static var current: SSHDiagnosticAttempt?

    private struct AttemptLines {
        let id: UUID
        var lines: [String] = []
        var isFinished = false
    }

    /// The attempts of each server, oldest first: those under way, and the finished ones until the next begins.
    private var attempts: [String: [AttemptLines]] = [:]
    private let lock = NSLock()

    static func key(host: String, port: Int, username: String) -> String {
        "\(username)@\(host.lowercased()):\(port)"
    }

    static func key(for server: HostConfig) -> String {
        key(host: server.hostname, port: server.port, username: server.username)
    }

    /// A new connect to `server`: clears the lines of that server's finished attempts only.
    func begin(for server: HostConfig) -> SSHDiagnosticAttempt {
        let key = Self.key(for: server)
        let attempt = SSHDiagnosticAttempt(server: key)
        lock.lock()
        attempts[key, default: []].removeAll(where: \.isFinished)
        attempts[key, default: []].append(AttemptLines(id: attempt.id))
        lock.unlock()
        return attempt
    }

    func log(_ msg: String) {
        log(msg, attempt: Self.current)
    }

    fileprivate func log(_ msg: String, attempt: SSHDiagnosticAttempt?) {
        let redacted = redactedSSHLogMessage(msg)
        if let attempt {
            update(attempt) {
                $0.lines.append(redacted)
                if $0.lines.count > Self.maxMessages { $0.lines.removeFirst($0.lines.count - Self.maxMessages) }
            }
        }
        // The lines name the server, and a paired Mac or a log archive can read the system log.
        sshLog.info("\(redacted, privacy: .private)")
    }

    fileprivate func finish(_ attempt: SSHDiagnosticAttempt) {
        update(attempt) { $0.isFinished = true }
    }

    /// Nothing for an attempt whose lines are already cleared: a late line must not bring them back.
    private func update(_ attempt: SSHDiagnosticAttempt, _ change: (inout AttemptLines) -> Void) {
        guard let server = attempt.server else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let index = attempts[server]?.firstIndex(where: { $0.id == attempt.id }) else { return }
        change(&attempts[server, default: []][index])
    }

    /// The lines of the newest connect to `server` alone, for a screen that has just started one.
    func dumpNewest(for server: HostConfig) -> String {
        lock.lock()
        defer { lock.unlock() }
        return attempts[Self.key(for: server)]?.last?.lines.joined(separator: "\n") ?? ""
    }

    /// The lines of the last connect to `server`. Of connects that overlapped, each keeps a part of its own.
    func dump(for server: HostConfig) -> String {
        lock.lock()
        let logs = (attempts[Self.key(for: server)] ?? []).map { $0.lines.joined(separator: "\n") }
        lock.unlock()
        guard logs.count > 1 else { return logs.first ?? "" }
        return logs.enumerated()
            .map { "Connection attempt \($0.offset + 1) of \(logs.count):\n\($0.element)" }
            .joined(separator: "\n\n")
    }
}

// MARK: - SSHConnectTimingRecorder

/// Thread-safe recorder for SSH connection-establishment phase timings.
///
/// One instance per `performConnect` attempt. Touched from three contexts:
/// - the connect `Task` (calling `markStart(.tcp)` / `markEnd(.tcp)`)
/// - the NIO event loop (via `HostKeyVerifier` and the auth completion handler)
/// - `MainActor` (inside `HostKeyVerifier`'s trust-validation `Task`)
///
/// `NSLock` keeps it simple — lock holds are sub-microsecond. Lives next to
/// `SSHDiagnosticLog` because it's the same diagnostic concern; co-located so
/// the file stays in the Nodex target without pbxproj surgery.
///
/// Exists only in a debug build that was started with `NODEX_SSH_CONNECT_TIMING=1`; every other connect
/// measures nothing.
final class SSHConnectTimingRecorder: @unchecked Sendable {
    private var logic = SSHConnectTimingLogic()
    private let lock = NSLock()

    /// Environment variable that turns the measurement on.
    static let environmentFlagName = "NODEX_SSH_CONNECT_TIMING"

    /// A recorder for one connect, or nil when nobody asked for the timing.
    static func makeIfRequested() -> SSHConnectTimingRecorder? {
        #if DEBUG
        return Foundation.ProcessInfo.processInfo.environment[environmentFlagName] == "1" ? SSHConnectTimingRecorder() : nil
        #else
        return nil
        #endif
    }

    /// Monotonic clock in seconds. `DispatchTime` is unaffected by wall-clock
    /// adjustments and has nanosecond precision.
    private static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    func markStart(_ phase: SSHConnectTimingLogic.Phase) {
        let t = Self.now()
        lock.lock()
        logic.recordStart(phase, at: t)
        lock.unlock()
    }

    func markEnd(_ phase: SSHConnectTimingLogic.Phase) {
        let t = Self.now()
        lock.lock()
        logic.recordEnd(phase, at: t)
        lock.unlock()
    }

    /// Convenience: end one phase and start another at the same instant.
    /// Used when one phase boundary is the next phase's start (`tcp` ends
    /// when `auth` begins). Single lock acquisition.
    func markEnd(_ phase: SSHConnectTimingLogic.Phase, andStart next: SSHConnectTimingLogic.Phase) {
        let t = Self.now()
        lock.lock()
        logic.recordEnd(phase, at: t)
        logic.recordStart(next, at: t)
        lock.unlock()
    }

    func snapshot() -> SSHConnectTimingLogic {
        lock.lock()
        let copy = logic
        lock.unlock()
        return copy
    }

    /// Logs the timings as a single line.
    func emit(to diagnostics: SSHDiagnosticAttempt) {
        diagnostics.log(snapshot().summaryLine())
    }
}
