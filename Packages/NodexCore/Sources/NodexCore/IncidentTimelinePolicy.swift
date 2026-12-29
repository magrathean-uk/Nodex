import Foundation

public struct ContainerIncidentEvent: Equatable, Sendable {
    public var timestamp: Date
    public var action: String
    public var actorName: String
    public var detail: String

    public init(timestamp: Date, action: String, actorName: String, detail: String) {
        self.timestamp = timestamp
        self.action = action
        self.actorName = actorName
        self.detail = detail
    }
}

public enum ContainerActivityTimelineKind: String, Codable, Equatable, Sendable {
    case event
    case log
    case action
}

public struct ContainerActivityTimelineEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ContainerActivityTimelineKind
    public var title: String
    public var detail: String
    public var timestamp: Date

    public init(
        id: String,
        kind: ContainerActivityTimelineKind,
        title: String,
        detail: String,
        timestamp: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
    }
}

/// The merged entries of one interval, newest first, and what a reader must know about them.
public struct ActivityTimelineContent: Equatable, Sendable {
    public static let cutNotice = "Not every entry is shown: older log lines are left out first."

    public var entries: [ContainerActivityTimelineEntry]
    /// Entries were left out to keep the list short.
    public var isCut: Bool
    /// The log answered with text that holds no entry, such as the notice that an account may not read the
    /// system journal. The interval is then unknown, not quiet.
    public var logWasUnreadable: Bool

    public init(entries: [ContainerActivityTimelineEntry], isCut: Bool = false, logWasUnreadable: Bool = false) {
        self.entries = entries
        self.isCut = isCut
        self.logWasUnreadable = logWasUnreadable
    }
}

/// Gives repeats a stable identity in source order, applies the limit and sorts newest first. Actions and then
/// events keep their places, because a busy log would otherwise push out the restart or crash a reader looks for.
private func limited(
    _ entries: [ContainerActivityTimelineEntry], maxEntries: Int, logWasUnreadable: Bool = false
) -> ActivityTimelineContent {
    let ids = ActivityIdentity.disambiguate(entries.map(\.id))
    var unique = entries
    for index in unique.indices { unique[index].id = ids[index] }
    // Stable sort: equal timestamps keep source order, so the same input always yields the same list.
    let ordered = unique.enumerated().sorted { lhs, rhs in
        lhs.element.timestamp != rhs.element.timestamp
            ? lhs.element.timestamp > rhs.element.timestamp
            : lhs.offset < rhs.offset
    }
    .map(\.element)
    let limit = max(1, maxEntries)
    guard ordered.count > limit else {
        return ActivityTimelineContent(entries: ordered, logWasUnreadable: logWasUnreadable)
    }
    let byImportance = [ContainerActivityTimelineKind.action, .event, .log].flatMap { kind in
        ordered.filter { $0.kind == kind }
    }
    let kept = Set(byImportance.prefix(limit).map(\.id))
    return ActivityTimelineContent(
        entries: ordered.filter { kept.contains($0.id) }, isCut: true, logWasUnreadable: logWasUnreadable)
}

public enum ContainerIncidentTimelinePolicy {
    public static func merge(
        events: [ContainerIncidentEvent],
        logText: String,
        actionTranscripts: [ActionTranscriptEntry],
        window: ActivityWindow? = nil,
        maxEntries: Int = 40
    ) -> ActivityTimelineContent {
        let eventEntries = events.filter { window?.contains($0.timestamp) ?? true }.map { event in
            ContainerActivityTimelineEntry(
                id: "event|\(event.timestamp.timeIntervalSince1970)|\(event.action)|\(event.actorName)",
                kind: .event,
                title: titleCase(event.action),
                detail: detailLine(time: event.timestamp, primary: event.actorName, secondary: event.detail),
                timestamp: event.timestamp
            )
        }

        let logEntries = parseDockerLogs(logText).filter { window?.contains($0.timestamp) ?? true }
        let actionEntries = actionTranscripts
            .filter { $0.feature.hasPrefix("docker.") && (window?.contains($0.timestamp) ?? true) }
            .map { entry in
                ContainerActivityTimelineEntry(
                    id: "action|\(entry.id.uuidString)",
                    kind: .action,
                    title: entry.feature.replacingOccurrences(of: ".", with: " "),
                    detail: detailLine(time: entry.timestamp, primary: entry.summary, secondary: entry.privilege),
                    timestamp: entry.timestamp
                )
            }

        return limited(eventEntries + logEntries + actionEntries, maxEntries: maxEntries)
    }

    private static func parseDockerLogs(_ raw: String) -> [ContainerActivityTimelineEntry] {
        // Each read owns its formatters. Never share mutable formatter state across concurrent reads.
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fractional.timeZone = TimeZone(secondsFromGMT: 0)
        let base = ISO8601DateFormatter()
        base.formatOptions = [.withInternetDateTime]
        base.timeZone = TimeZone(secondsFromGMT: 0)

        return raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let stamp = parts.first else { return nil }
            let token = String(stamp)
            guard let timestamp = fractional.date(from: token) ?? base.date(from: token) else { return nil }
            let message = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "log line"
            guard !message.isEmpty else { return nil }
            return ContainerActivityTimelineEntry(
                id: "log|\(timestamp.timeIntervalSince1970)|\(message)",
                kind: .log,
                title: "Log",
                detail: detailLine(time: timestamp, primary: message, secondary: nil),
                timestamp: timestamp
            )
        }
    }

    private static func titleCase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "Event" }
        return first.uppercased() + trimmed.dropFirst()
    }

    private static func detailLine(time: Date, primary: String, secondary: String?) -> String {
        let stamp = time.formatted(date: .omitted, time: .shortened)
        let tail = secondary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tail, !tail.isEmpty {
            return "\(stamp) • \(primary) • \(tail)"
        }
        return "\(stamp) • \(primary)"
    }
}

public enum ServiceIncidentTimelinePolicy {
    public static func merge(
        journalLines: String,
        actionTranscripts: [ActionTranscriptEntry],
        window: ActivityWindow? = nil,
        maxEntries: Int = 40
    ) -> ActivityTimelineContent {
        let parsed = parseJournalLines(journalLines)
        let logs = parsed.filter { window?.contains($0.timestamp) ?? true }
        let actions = actionTranscripts
            .filter { $0.feature.hasPrefix("service.") && (window?.contains($0.timestamp) ?? true) }
            .map { entry in
                ContainerActivityTimelineEntry(
                    id: "service-action|\(entry.id.uuidString)",
                    kind: .action,
                    title: entry.feature.replacingOccurrences(of: ".", with: " "),
                    detail: serviceDetailLine(time: entry.timestamp, primary: entry.summary, secondary: entry.privilege),
                    timestamp: entry.timestamp
                )
            }

        return limited(
            actions + logs, maxEntries: maxEntries, logWasUnreadable: parsed.isEmpty && holdsNotice(journalLines))
    }

    /// Whether the text has a line that is neither empty nor one of journalctl's own marks (`-- No entries --`).
    private static func holdsNotice(_ raw: String) -> Bool {
        raw.split(whereSeparator: \.isNewline).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !trimmed.hasPrefix("--")
        }
    }

    private static func parseJournalLines(_ raw: String) -> [ContainerActivityTimelineEntry] {
        let dates = JournalDates()
        return raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let stamp = parts.first, let timestamp = dates.parse(String(stamp)) else { return nil }
            let message = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "journal line"
            guard !message.isEmpty else { return nil }
            return ContainerActivityTimelineEntry(
                id: "service-log|\(timestamp.timeIntervalSince1970)|\(message)",
                kind: .log,
                title: "Journal",
                detail: serviceDetailLine(time: timestamp, primary: message, secondary: nil),
                timestamp: timestamp
            )
        }
    }

    static func parseJournalTimestamp(_ raw: String) -> Date? {
        JournalDates().parse(raw)
    }

    private struct JournalDates {
        let colonTZ = DateFormatter()
        let plainTZ = DateFormatter()

        init() {
            colonTZ.locale = Locale(identifier: "en_US_POSIX")
            colonTZ.timeZone = TimeZone(secondsFromGMT: 0)
            colonTZ.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
            plainTZ.locale = Locale(identifier: "en_US_POSIX")
            plainTZ.timeZone = TimeZone(secondsFromGMT: 0)
            plainTZ.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        }

        func parse(_ raw: String) -> Date? {
            colonTZ.date(from: raw) ?? plainTZ.date(from: raw)
        }
    }

    private static func serviceDetailLine(time: Date, primary: String, secondary: String?) -> String {
        let stamp = time.formatted(date: .omitted, time: .shortened)
        let tail = secondary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tail, !tail.isEmpty {
            return "\(stamp) • \(primary) • \(tail)"
        }
        return "\(stamp) • \(primary)"
    }
}
