import Foundation

/// One page of a container's log as `docker logs --timestamps` prints it, oldest line first.
public struct ContainerLogPage: Equatable, Sendable {
    /// The newest `limit` lines.
    public let text: String
    /// There was at least one line more. The server is asked for one above the limit, because a page that is just full
    /// leaves nothing out.
    public let isCut: Bool
    /// The time of the oldest line on the page.
    public let oldest: Date?

    public init(raw: String, limit: Int) {
        var lines = raw.split(whereSeparator: \.isNewline)
        isCut = lines.count > limit
        if isCut {
            lines = Array(lines.suffix(limit))
            text = lines.joined(separator: "\n")
        } else {
            text = raw
        }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime]
        // An error of the runtime stands among the lines without a time.
        oldest = lines.lazy
            .compactMap { DockerOutputParser.date(fromRFC3339: String($0.prefix { $0 != " " }), dates: dates) }
            .first
    }

    /// The end of the page that goes on before the oldest line: its microsecond is read again rather than lose
    /// what else was written in it. Nil when that is no step back. A `Date` holds a time to a fraction of a
    /// microsecond, which is added so that rounding never ends the page before the line.
    fileprivate func continuation(before windowEnd: Date?) -> Date? {
        guard let oldest else { return nil }
        let next = Date(timeIntervalSince1970: (oldest.timeIntervalSince1970 * 1_000_000 + 0.3).rounded(.up) / 1_000_000)
        if let windowEnd, next >= windowEnd { return nil }
        return next
    }

    /// The end that gets past a page whose lines all have one time: right before that time.
    fileprivate var pastOldest: Date? {
        oldest.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 * 1_000_000 - 0.7).rounded(.down) / 1_000_000) }
    }
}

/// Which part of a container's log the screen shows, and where Older and Newer lead from there. Every step starts at
/// the read on screen, never at the clock: the user may look at it for a while.
public struct ContainerLogPager: Equatable, Sendable {
    /// Lines, or matches of a search, on one page.
    public static let lineLimit = 1_000
    /// What to ask the server for: the line above the limit shows that the page leaves something out.
    public static let requestedLines = lineLimit + 1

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

    /// What a page above the line limit leaves out.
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
    /// The ends of the pages passed on the way back, newest first, so that Newer goes over the same ones.
    private var newerEnds: [Date] = []

    public init() {}

    public var isLatest: Bool { windowEnd == nil }

    public var cut: Cut? {
        guard let page, page.isCut else { return nil }
        return page.continuation(before: read?.windowEnd) == nil ? .skips : .continues
    }

    /// Where the lines shown begin.
    public var start: Date? {
        page?.isCut == true ? page?.oldest ?? read?.start : read?.start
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
        case .skips:
            // The whole page lies within one microsecond, so reading it again would never get past it.
            windowEnd = page?.pastOldest ?? read.start
        case nil:
            windowEnd = read.start
        }
    }

    /// The next page towards now, `minutes` long. It begins no later than the page on screen ends: a page passed on
    /// the way back is used only while the window reaches back that far.
    public mutating func showNewer(minutes: Int, now: Date) {
        guard windowEnd != nil, let read else { return }
        var next = read.end.addingTimeInterval(Double(minutes * 60))
        if let passed = newerEnds.last, passed <= next {
            newerEnds.removeLast()
            next = passed
        }
        windowEnd = next >= now ? nil : next
        if windowEnd == nil { newerEnds = [] }
    }

    public mutating func showLatest() {
        windowEnd = nil
        newerEnds = []
    }
}
