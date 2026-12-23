import Foundation

/// One page of a service's journal in `--output=short-iso` form, oldest line first.
public struct ServiceJournalPage: Equatable, Sendable {
    public let lines: [String]
    /// The page holds as many entries as were asked for, so its window can hold older ones.
    public let reachedLimit: Bool
    /// The time of the oldest entry on the page.
    public let oldest: Date?

    public init(raw: String, limit: Int) {
        var lines: [String] = []
        var stamps: [String] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line != "-- No entries --" else { continue }
            lines.append(line)
            // journalctl indents the further lines of a message, so only an entry starts with its time.
            if let stamp = Self.stamp(of: rawLine) { stamps.append(stamp) }
        }
        self.lines = lines
        reachedLimit = stamps.count >= limit
        oldest = stamps.first.flatMap(ServiceIncidentTimelinePolicy.parseJournalTimestamp)
    }

    private static func stamp(of line: Substring) -> String? {
        guard let first = line.first, first.isASCII, first.isNumber else { return nil }
        let token = line.prefix { !$0.isWhitespace }
        return token.count >= 19 && token.dropFirst(10).first == "T" ? String(token) : nil
    }

    /// Where the next older page ends. After a full page that is its oldest entry, not the start of its window:
    /// the entries in between were never shown. `windowEnd` is nil for the page of the latest entries.
    public func olderWindowEnd(windowEnd: Date?, readAt: Date, windowMinutes: Int) -> Date {
        guard reachedLimit, let oldest else {
            return (windowEnd ?? readAt).addingTimeInterval(-Double(windowMinutes) * 60)
        }
        // The times are whole seconds: read the oldest one again rather than lose the rest of it.
        let next = oldest.addingTimeInterval(1)
        guard let windowEnd, next >= windowEnd else { return next }
        // The whole page lies within that second, so reading it again would never get past it.
        return min(oldest, windowEnd.addingTimeInterval(-1))
    }
}
