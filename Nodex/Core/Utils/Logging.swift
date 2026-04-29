import Foundation
import NodexCore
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
    RedactionLogic.redactedSSHLogMessage(message)
}
