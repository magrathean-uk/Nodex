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

/// What every entry of one action has in common, whatever its outcome. The caller passes only what differs: the
/// result and its times. A simulated action can record another privilege than the real one, so each has its own.
public struct ActionTranscriptSubject: Equatable, Sendable {
    /// The server that the confirmation named, never the one selected when the action ends.
    public var serverID: UUID
    public var feature: String
    public var target: String
    public var command: String
    public var privilege: String

    public init(serverID: UUID, feature: String, target: String, command: String, privilege: String) {
        self.serverID = serverID
        self.feature = feature
        self.target = target
        self.command = command
        self.privilege = privilege
    }

    public func entry(
        summary: String, evidence: String, outcome: ActionTranscriptOutcome, timestamp: Date, duration: TimeInterval
    ) -> ActionTranscriptEntry {
        ActionTranscriptEntry(
            serverID: serverID, feature: feature, target: target, command: command, privilege: privilege,
            summary: summary, evidence: evidence, outcome: outcome, timestamp: timestamp, duration: duration)
    }
}

public enum ActionTranscriptScope {
    /// Newest-first entries recorded for `serverID`, optionally narrowed to one resource and feature. `featurePrefix`
    /// ("service.") takes all actions of one kind: a server can have the name of one of its services.
    /// Entries without a server identity are never returned, so older history is not guessed onto a server.
    public static func entries(
        _ all: [ActionTranscriptEntry],
        serverID: UUID,
        target: String? = nil,
        feature: String? = nil,
        featurePrefix: String? = nil,
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        let filtered = all.filter { entry in
            guard entry.serverID == serverID else { return false }
            // The interval is applied before the limit, so a busy later period cannot push an earlier one out.
            if let window, !window.contains(entry.timestamp) { return false }
            if let target, entry.target != target { return false }
            if let feature, entry.feature != feature { return false }
            if let featurePrefix, !entry.feature.hasPrefix(featurePrefix) { return false }
            return true
        }
        return Array(filtered.suffix(max(0, limit)).reversed())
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
