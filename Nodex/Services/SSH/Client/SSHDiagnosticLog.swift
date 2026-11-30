import Foundation
import NodexCore
import os.log

private let sshLog = Logger.ssh

/// One connect attempt's diagnostic lines: they go to its server's log only (D74, issue #26 item 5).
struct SSHDiagnosticAttempt: Sendable {
    /// nil: the system log only, no server's lines.
    let key: String?

    static let unscoped = SSHDiagnosticAttempt(key: nil)

    func log(_ msg: String) {
        SSHDiagnosticLog.shared.log(msg, key: key)
    }
}

/// Thread-safe collector for SSH diagnostic messages during connection attempts, kept per server
/// (user@host:port) so one server's connect neither wipes nor mixes into another's (D74).
/// Captured messages are included in error output so the user can see exactly where auth failed.
final class SSHDiagnosticLog: @unchecked Sendable {
    static let shared = SSHDiagnosticLog()
    private static let maxMessages = 1000

    /// The attempt that code without one of its own (the host-key trust adapter) logs to.
    @TaskLocal static var current: SSHDiagnosticAttempt?

    private var messages: [String: [String]] = [:]
    private let lock = NSLock()

    static func key(host: String, port: Int, username: String) -> String {
        "\(username)@\(host.lowercased()):\(port)"
    }

    static func key(for server: HostConfig) -> String {
        key(host: server.hostname, port: server.port, username: server.username)
    }

    /// A new connect to `server`: clears that server's lines only.
    func begin(for server: HostConfig) -> SSHDiagnosticAttempt {
        let key = Self.key(for: server)
        lock.lock()
        messages[key] = []
        lock.unlock()
        return SSHDiagnosticAttempt(key: key)
    }

    func log(_ msg: String) {
        log(msg, key: Self.current?.key)
    }

    func log(_ msg: String, key: String?) {
        let redacted = redactedSSHLogMessage(msg)
        if let key {
            lock.lock()
            messages[key, default: []].append(redacted)
            if let count = messages[key]?.count, count > Self.maxMessages {
                messages[key]?.removeFirst(count - Self.maxMessages)
            }
            lock.unlock()
        }
        sshLog.info("\(redacted, privacy: .public)")
    }

    func dump(for server: HostConfig) -> String {
        dump(key: Self.key(for: server))
    }

    func dump(host: String, port: Int, username: String) -> String {
        dump(key: Self.key(host: host, port: port, username: username))
    }

    private func dump(key: String) -> String {
        lock.lock()
        let result = (messages[key] ?? []).joined(separator: "\n")
        lock.unlock()
        return result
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
/// Emission of the summary line via `SSHDiagnosticLog` is gated behind the
/// `NODEX_SSH_CONNECT_TIMING=1` environment variable — zero footprint in
/// release builds. The recorder still tracks timestamps regardless, which
/// lets future in-app diagnostics surface the data without a rebuild.
final class SSHConnectTimingRecorder: @unchecked Sendable {
    private var logic = SSHConnectTimingLogic()
    private let lock = NSLock()

    /// Environment variable that opts into emission of the summary log line.
    static let environmentFlagName = "NODEX_SSH_CONNECT_TIMING"

    /// Whether emission is enabled for this process. Disambiguated against the
    /// Nodex-target `ProcessInfo` struct (server-side process model) — we want
    /// Foundation's process-info singleton here.
    static var isEmissionEnabled: Bool {
        Foundation.ProcessInfo.processInfo.environment[environmentFlagName] == "1"
    }

    /// Monotonic clock in seconds. `DispatchTime` is unaffected by wall-clock
    /// adjustments and has nanosecond precision.
    private static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    func reset() {
        lock.lock()
        logic = SSHConnectTimingLogic()
        lock.unlock()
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

    /// Emit a single-line summary via `SSHDiagnosticLog` if the env flag is set.
    /// Always safe to call — silent no-op when the flag is absent.
    func emitIfEnabled(to diagnostics: SSHDiagnosticAttempt) {
        guard Self.isEmissionEnabled else { return }
        diagnostics.log(snapshot().summaryLine())
    }
}
