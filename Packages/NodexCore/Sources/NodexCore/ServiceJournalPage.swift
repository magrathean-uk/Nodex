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

/// What the journal sheet of a service shows. The first load, a pull to refresh and the paging buttons can overlap;
/// only the newest read may change the page, its time, the error or the loading state.
public struct ServiceJournalPager: Equatable, Sendable {
    /// One read with the interval it asked for. It keeps them, whatever is chosen while it is under way.
    public struct Read: Equatable, Sendable {
        public let minutes: Int
        /// Where the page ends; nil for the latest entries.
        public let windowEnd: Date?
        public let startedAt: Date
        fileprivate let number: Int
    }

    /// The newest read: the one on screen, or the one being fetched in its place.
    public private(set) var read: Read?
    /// The page on screen; nil until one was read.
    public private(set) var page: ServiceJournalPage?
    public private(set) var errorMessage: String?
    public private(set) var isLoading = false
    private var windowEnd: Date?
    /// The ends of the newer pages passed on the way here, so that Newer goes back over the same ones.
    private var newerWindowEnds: [Date?] = []
    private var lastNumber = 0

    public init() {}

    public var isLatest: Bool { windowEnd == nil }

    /// The period on screen. A full page begins at its oldest entry, not at the start of the period asked for.
    public var period: (start: Date, end: Date)? {
        guard let read else { return nil }
        let end = read.windowEnd ?? read.startedAt
        let start = end.addingTimeInterval(-Double(read.minutes * 60))
        return (page?.reachedLimit == true ? page?.oldest ?? start : start, end)
    }

    public mutating func begin(minutes: Int, at now: Date) -> Read {
        lastNumber += 1
        let read = Read(minutes: minutes, windowEnd: windowEnd, startedAt: now, number: lastNumber)
        self.read = read
        page = nil
        errorMessage = nil
        isLoading = true
        return read
    }

    /// False when a newer read has begun: this answer is about something that is not on screen any more.
    public mutating func finish(_ read: Read, with result: Result<ServiceJournalPage, any Error>) -> Bool {
        guard read.number == lastNumber else { return false }
        isLoading = false
        switch result {
        case .success(let page): self.page = page
        case .failure(let error): errorMessage = error.localizedDescription
        }
        return true
    }

    /// False, and nothing changes, while no page is on screen.
    public mutating func showOlder() -> Bool {
        guard let page, let read else { return false }
        newerWindowEnds.append(windowEnd)
        windowEnd = page.olderWindowEnd(windowEnd: read.windowEnd, readAt: read.startedAt, windowMinutes: read.minutes)
        return true
    }

    public mutating func showNewer() {
        windowEnd = newerWindowEnds.popLast() ?? nil
    }

    public mutating func showLatest() {
        windowEnd = nil
        newerWindowEnds = []
    }
}
