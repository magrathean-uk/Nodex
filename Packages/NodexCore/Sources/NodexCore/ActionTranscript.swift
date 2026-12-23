import Foundation

public enum ActionTranscriptOutcome: String, Codable, Equatable, Sendable {
    case success
    case failure
    /// The command was sent, but its answer was lost: it may have worked.
    case unknown
}

public struct ActionTranscriptEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// The server the action ran on. `nil` for older entries recorded before servers were tracked; those are never
    /// matched to any server.
    public var serverID: UUID?
    public var feature: String
    public var target: String
    public var command: String
    public var privilege: String
    public var summary: String
    public var evidence: String
    public var outcome: ActionTranscriptOutcome
    public var timestamp: Date
    public var duration: TimeInterval

    public init(
        id: UUID = UUID(),
        serverID: UUID? = nil,
        feature: String,
        target: String,
        command: String,
        privilege: String,
        summary: String,
        evidence: String,
        outcome: ActionTranscriptOutcome,
        timestamp: Date,
        duration: TimeInterval
    ) {
        self.id = id
        self.serverID = serverID
        self.feature = feature
        self.target = target
        self.command = command
        self.privilege = privilege
        self.summary = summary
        self.evidence = evidence
        self.outcome = outcome
        self.timestamp = timestamp
        self.duration = duration
    }
}

public enum ActionTranscriptScope {
    /// Newest-first entries recorded for `serverID`, optionally narrowed to one resource and feature.
    /// Entries without a server identity are never returned, so older history is not guessed onto a server.
    public static func entries(
        _ all: [ActionTranscriptEntry],
        serverID: UUID,
        target: String? = nil,
        feature: String? = nil,
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        let filtered = all.filter { entry in
            guard entry.serverID == serverID else { return false }
            // The interval is applied before the limit, so a busy later period cannot push an earlier one out.
            if let window, !window.contains(entry.timestamp) { return false }
            if let target, entry.target != target { return false }
            if let feature, entry.feature != feature { return false }
            return true
        }
        return Array(filtered.suffix(max(0, limit)).reversed())
    }
}

public struct ActionTranscriptRecorder: Sendable {
    public private(set) var recent: [ActionTranscriptEntry] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 100) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func record(_ entry: ActionTranscriptEntry) {
        recent.append(entry)
        if recent.count > maxEntries {
            recent.removeFirst(recent.count - maxEntries)
        }
    }
}

public enum ActionTranscriptFormatter {
    public static func sanitize(_ raw: String, maxLength: Int = 1_200) -> String {
        let redacted = RedactionPolicy.redact(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard redacted.count > maxLength else { return redacted }
        return String(redacted.prefix(maxLength)) + "..."
    }

    public static func renderLine(_ entry: ActionTranscriptEntry) -> String {
        let duration = String(format: "%.2fs", entry.duration)
        return "\(entry.timestamp.formatted(date: .abbreviated, time: .standard)) \(entry.feature) \(entry.target) \(entry.outcome.rawValue) \(duration) privilege=\(entry.privilege)"
    }
}
