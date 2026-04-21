import Foundation
import os

/// Structured logging for the Nodex app.
/// Usage: `Logger.ssh.info("Connected to host")`
extension Logger {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.magrathean.nodex"

    /// Connection lifecycle and reconnect decisions
    static let connection = Logger(subsystem: subsystem, category: "connection")

    /// Poll scheduling and poll-loop execution
    static let polling = Logger(subsystem: subsystem, category: "polling")

    /// App lifecycle transitions and background handling
    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")

    /// Persistence and store operations
    static let store = Logger(subsystem: subsystem, category: "store")

    /// SSH connection, authentication, and command execution
    static let ssh = Logger(subsystem: subsystem, category: "ssh")

    /// Metric polling, storage, and history
    static let metrics = Logger(subsystem: subsystem, category: "metrics")

    /// Data migration and persistence
    static let data = Logger(subsystem: subsystem, category: "data")

    /// Network monitoring and streaming
    static let network = Logger(subsystem: subsystem, category: "network")

    /// UI-related logging (key import, export, etc.)
    static let ui = Logger(subsystem: subsystem, category: "ui")

    /// Subscription and paywall
    static let subscription = Logger(subsystem: subsystem, category: "subscription")
}

func redactedSSHLogMessage(_ message: String) -> String {
    var value = message
    value = redactingRegex(
        pattern: #"(?i)\b(password|passphrase|token|secret|api[_-]?key|private[_-]?key)\s*[:=]\s*([^\s,;]+)"#,
        in: value,
        template: "$1=[redacted]"
    )
    value = redactingRegex(
        pattern: #"(?i)\b(username|user)\s*[:=]\s*([^\s,;]+)"#,
        in: value,
        template: "$1=[redacted]"
    )
    value = redactingRegex(
        pattern: #"(?i)\b(authorization)\s*:\s*bearer\s+[^\s,;]+"#,
        in: value,
        template: "Authorization: Bearer [redacted]"
    )
    value = redactingRegex(
        pattern: #"-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----"#,
        in: value,
        template: "[redacted private key]"
    )
    return value
}

private func redactingRegex(pattern: String, in value: String, template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
        return value
    }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: template)
}
