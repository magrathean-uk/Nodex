import Foundation

/// One page of a container's log as `docker logs --timestamps` prints it, oldest line first.
public struct ContainerLogPage: Equatable, Sendable {
    /// The page holds as many lines as were asked for, so its window can hold older ones.
    public let reachedLimit: Bool
    /// The time of the oldest line on the page.
    public let oldest: Date?

    public init(raw: String, limit: Int) {
        let lines = raw.split(whereSeparator: \.isNewline)
        reachedLimit = lines.count >= limit
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime]
        // An error of the runtime stands among the lines without a time.
        oldest = lines.lazy
            .compactMap { DockerOutputParser.date(fromRFC3339: String($0.prefix { $0 != " " }), dates: dates) }
            .first
    }

    /// The end of the page that goes on before the oldest line: its millisecond is read again rather than lose
    /// what else was written in it. Nil when that is no step back. A `Date` holds a time to less than a microsecond,
    /// which is added so that rounding never ends the page before the line.
    fileprivate func continuation(before windowEnd: Date?) -> Date? {
        guard let oldest else { return nil }
        let next = Date(timeIntervalSince1970: (oldest.timeIntervalSince1970 * 1_000 + 0.001).rounded(.up) / 1_000)
        if let windowEnd, next >= windowEnd { return nil }
        return next
    }
}

/// Which part of a container's log the screen shows, and where Older and Newer lead from there. Every step starts at
/// the read on screen, never at the clock: the user may look at it for a while.
public struct ContainerLogPager: Equatable, Sendable {
    /// Lines, or matches of a search, on one page.
    public static let lineLimit = 1_000

    /// The window and search one log was read with. A log is labelled with these, never with controls changed since.
    public struct Read: Equatable, Sendable {
        public let minutes: Int
        public let search: String?
        /// The end to ask for; nil reads the latest lines.
        public let windowEnd: Date?
        /// The end of what is shown. The latest lines end when their answer arrived.
        public fileprivate(set) var end: Date

        public var start: Date { end.addingTimeInterval(-Double(minutes * 60)) }
    }

    /// What a page that reached the line limit leaves out.
    public enum Cut: Equatable, Sendable {
        /// Older goes on right before the oldest line shown.
        case continues
        /// Older goes on further back, because the page gives no point to go on from.
        case skips
    }

    /// The newest read: the log shown, or the one being fetched in its place.
    public private(set) var read: Read?
    /// What the read brought; nil until it ends and after a failure.
    public private(set) var page: ContainerLogPage?
    private var windowEnd: Date?
    /// The ends of the pages passed on the way back, so that Newer goes over the same ones.
    private var newerEnds: [Date] = []

    public init() {}

    public var isLatest: Bool { windowEnd == nil }

    public var cut: Cut? {
        guard let page, page.reachedLimit else { return nil }
        return page.continuation(before: read?.windowEnd) == nil ? .skips : .continues
    }

    /// Where the lines shown begin.
    public var start: Date? {
        page?.reachedLimit == true ? page?.oldest ?? read?.start : read?.start
    }

    public mutating func begin(minutes: Int, search: String?, at now: Date) -> Read {
        let read = Read(minutes: minutes, search: search, windowEnd: windowEnd, end: windowEnd ?? now)
        self.read = read
        page = nil
        return read
    }

    /// Ends the newest read; `raw` is nil when it failed.
    public mutating func finish(_ raw: String?, at now: Date) {
        if read?.windowEnd == nil { read?.end = now }
        page = raw.map { ContainerLogPage(raw: $0, limit: Self.lineLimit) }
    }

    /// The window right before the one shown, or the rest of that one when the line limit cut it.
    public mutating func showOlder() {
        guard let read else { return }
        newerEnds.append(read.end)
        switch cut {
        case .continues:
            windowEnd = page?.continuation(before: read.windowEnd)
        case .skips where page?.oldest != nil:
            // The whole page lies within one millisecond, so reading it again would never get past it.
            windowEnd = read.end.addingTimeInterval(-0.001)
        case .skips, nil:
            windowEnd = read.start
        }
    }

    public mutating func showNewer(now: Date) {
        guard let windowEnd, let read else { return }
        let next = newerEnds.popLast() ?? windowEnd.addingTimeInterval(Double(read.minutes * 60))
        self.windowEnd = next >= now ? nil : next
    }

    public mutating func showLatest() {
        windowEnd = nil
        newerEnds = []
    }
}
