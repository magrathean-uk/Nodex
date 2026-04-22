import Foundation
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
