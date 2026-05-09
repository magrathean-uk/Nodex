import Foundation
import NodexCore
import os.log

private let sshLog = Logger.ssh

/// Thread-safe collector for SSH diagnostic messages during connection attempts.
/// Captured messages are included in error output so the user can see exactly where auth failed.
final class SSHDiagnosticLog: @unchecked Sendable {
    static let shared = SSHDiagnosticLog()
    private static let maxMessages = 1000

    private var messages: [String] = []
    private let lock = NSLock()

    func reset() {
        lock.lock()
        messages.removeAll()
        lock.unlock()
    }

    func log(_ msg: String) {
        let redacted = redactedSSHLogMessage(msg)
        lock.lock()
        messages.append(redacted)
        if messages.count > Self.maxMessages {
            messages.removeFirst(messages.count - Self.maxMessages)
        }
        lock.unlock()
        sshLog.info("\(redacted, privacy: .public)")
    }

    func dump() -> String {
        lock.lock()
        let result = messages.joined(separator: "\n")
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
    func emitIfEnabled() {
        guard Self.isEmissionEnabled else { return }
        SSHDiagnosticLog.shared.log(snapshot().summaryLine())
    }
}
