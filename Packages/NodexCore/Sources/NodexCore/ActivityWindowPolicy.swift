import Foundation

/// A dated interval whose boundaries are fixed when a request starts, so a later clock tick or control change
/// cannot relabel the result that comes back (issue #51).
public struct ActivityWindow: Equatable, Hashable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public func contains(_ date: Date) -> Bool { date >= start && date <= end }
}

/// What the person has chosen: a duration and an end point (`nil` is "latest"). `refresh` counts explicit reloads.
public struct ActivitySelection: Equatable, Hashable, Sendable {
    public static let minuteRange = 30...720
    public static let minuteStep = 30

    public var minutes: Int
    public var end: Date?
    public var refresh: Int

    public init(minutes: Int = 180, end: Date? = nil, refresh: Int = 0) {
        self.minutes = min(max(minutes, Self.minuteRange.lowerBound), Self.minuteRange.upperBound)
        self.end = end
        self.refresh = refresh
    }

    public var isLatest: Bool { end == nil }

    /// The interval this selection means at `now`. The result is frozen: pass it to every read for one refresh.
    public func window(now: Date) -> ActivityWindow {
        let resolvedEnd = end ?? now
        return ActivityWindow(start: resolvedEnd.addingTimeInterval(-Double(minutes * 60)), end: resolvedEnd)
    }

    /// Moves back by one duration from the interval currently shown.
    public func older(now: Date) -> ActivitySelection {
        var next = self
        next.end = window(now: now).start
        return next
    }

    /// Moves forward by one duration; reaching the present returns to "latest".
    public func newer(now: Date) -> ActivitySelection {
        guard let end else { return self }
        var next = self
        let candidate = end.addingTimeInterval(Double(minutes * 60))
        next.end = candidate >= now ? nil : candidate
        return next
    }

    public func reloaded() -> ActivitySelection {
        var next = self
        next.refresh += 1
        return next
    }
}

public enum ActivityIdentity {
    /// Keeps identical-looking entries individually identifiable: repeats of an id get a stable ordinal suffix in
    /// source order. The first occurrence keeps its original id. An ordinal that would spell an id of the source,
    /// such as a log line that itself ends in "#2", is passed over, so the results are always distinct.
    public static func disambiguate(_ ids: [String]) -> [String] {
        let literal = Set(ids)
        var lastOrdinal: [String: Int] = [:]
        return ids.map { id in
            guard var ordinal = lastOrdinal[id] else {
                lastOrdinal[id] = 1
                return id
            }
            repeat { ordinal += 1 } while literal.contains("\(id)#\(ordinal)")
            lastOrdinal[id] = ordinal
            return "\(id)#\(ordinal)"
        }
    }
}

public enum ActivityReadOutcome: Equatable, Sendable {
    case loaded(ActivityTimelineContent)
    /// The remote read did not complete. This is not an empty period.
    case interrupted
}

/// Holds the last applied result and the request in flight, and decides what the screen may show.
/// Only the newest request may change the result, so rapid control changes leave the last selection on screen.
public struct ActivityTimelineModel: Equatable, Sendable {
    public struct Request: Equatable, Sendable {
        public let window: ActivityWindow
        fileprivate let sequence: Int
    }

    public enum Status: Equatable, Sendable {
        case loading
        case loaded
        case empty
        /// The read finished but its log could not be read, and nothing else happened. Not an empty period.
        case unreadable
        case interrupted
    }

    public struct Presentation: Equatable, Sendable {
        public var status: Status
        public var entries: [ContainerActivityTimelineEntry]
        /// Entries were left out to keep the list short.
        public var isCut: Bool
        /// The log of this read could not be read; `entries` then hold only what came from elsewhere.
        public var logWasUnreadable: Bool
        /// The interval `entries` belong to. `nil` before the first result.
        public var shownWindow: ActivityWindow?
        /// The interval most recently asked for.
        public var requestedWindow: ActivityWindow?
        public var readAt: Date?
        /// `true` when what is shown was read for a different interval than the one selected.
        public var isShowingEarlierSelection: Bool {
            guard let shownWindow, let requestedWindow else { return false }
            return shownWindow != requestedWindow
        }
        /// `true` when the last read failed and `entries` are an earlier successful read.
        public var isCachedAfterFailure: Bool { status == .interrupted && shownWindow != nil }
    }

    private var latest = 0
    private var pending: Request?
    private var requested: ActivityWindow?
    private var failed = false
    private struct Applied: Equatable, Sendable {
        var window: ActivityWindow
        var content: ActivityTimelineContent
        var readAt: Date
    }
    private var applied: Applied?

    public init() {}

    public mutating func begin(window: ActivityWindow) -> Request {
        latest += 1
        let request = Request(window: window, sequence: latest)
        pending = request
        requested = window
        return request
    }

    /// Returns `false` when a newer request superseded this one and the outcome was dropped.
    @discardableResult
    public mutating func finish(_ request: Request, outcome: ActivityReadOutcome, now: Date) -> Bool {
        guard request.sequence == latest else { return false }
        pending = nil
        switch outcome {
        case .loaded(let content):
            applied = Applied(window: request.window, content: content, readAt: now)
            failed = false
        case .interrupted:
            failed = true
        }
        return true
    }

    /// Ends a request that was cancelled before it produced an outcome, without touching the shown result.
    public mutating func abandon(_ request: Request) {
        guard request.sequence == latest else { return }
        pending = nil
    }

    public var presentation: Presentation {
        let status: Status
        if pending != nil {
            status = .loading
        } else if failed {
            status = .interrupted
        } else if let applied {
            if !applied.content.entries.isEmpty {
                status = .loaded
            } else {
                status = applied.content.logWasUnreadable ? .unreadable : .empty
            }
        } else {
            status = .loading
        }
        return Presentation(
            status: status,
            entries: applied?.content.entries ?? [],
            isCut: applied?.content.isCut ?? false,
            logWasUnreadable: applied?.content.logWasUnreadable ?? false,
            shownWindow: applied?.window,
            requestedWindow: requested,
            readAt: applied?.readAt
        )
    }
}
