import Foundation

/// A value with the time it was actually observed.
public struct FleetTimedValue: Equatable, Sendable {
    public var value: Double
    public var observedAt: Date
    public init(value: Double, observedAt: Date) {
        self.value = value
        self.observedAt = observedAt
    }
}

/// The newest measured value per field for one server, kept apart from detailed history.
public struct FleetLatestReadings: Equatable, Sendable {
    public var cpu: FleetTimedValue?
    public var memory: FleetTimedValue?
    public var disk: FleetTimedValue?
    /// When the newest sample of any kind was taken: measured or not, stored in history or not.
    public var lastSampleAt: Date?

    public init(
        cpu: FleetTimedValue? = nil, memory: FleetTimedValue? = nil,
        disk: FleetTimedValue? = nil, lastSampleAt: Date? = nil
    ) {
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.lastSampleAt = lastSampleAt
    }

    /// Folds one sample in. A field only moves forward in time, so out-of-order samples and cold loads
    /// that arrive after a live sample cannot replace a newer reading; only one dated ahead of `now`, from a
    /// time when the clock was wrong, gives way. Nil fields leave the old value.
    public mutating func record(
        timestamp: Date, cpu: Double?, memory: Double?, disk: Double?, diskObservedAt: Date? = nil,
        now: Date = .now
    ) {
        if ClockPolicy.replaces(timestamp, lastSampleAt, now: now) { lastSampleAt = timestamp }
        Self.advance(&self.cpu, cpu, at: timestamp, now: now)
        Self.advance(&self.memory, memory, at: timestamp, now: now)
        Self.advance(&self.disk, disk, at: diskObservedAt ?? timestamp, now: now)
    }

    /// Keeps the newer of each field, so a cold load cannot replace a reading recorded live meanwhile.
    public mutating func merge(_ other: FleetLatestReadings, now: Date = .now) {
        if let theirs = other.lastSampleAt, ClockPolicy.replaces(theirs, lastSampleAt, now: now) {
            lastSampleAt = theirs
        }
        for (slot, value) in [(\FleetLatestReadings.cpu, other.cpu), (\.memory, other.memory), (\.disk, other.disk)] {
            guard let value else { continue }
            guard ClockPolicy.replaces(value.observedAt, self[keyPath: slot]?.observedAt, now: now) else { continue }
            self[keyPath: slot] = value
        }
    }

    private static func advance(_ slot: inout FleetTimedValue?, _ value: Double?, at date: Date, now: Date) {
        guard let value, value.isFinite else { return }
        if let current = slot, current.observedAt != date,
            !ClockPolicy.replaces(date, current.observedAt, now: now) { return }
        slot = FleetTimedValue(value: value, observedAt: date)
    }
}

public enum FleetCoverageState: Equatable, Sendable {
    case fresh, delayed, stale, unavailable, neverObserved
    /// The app is not polling this server, so old or missing readings say nothing about its health.
    case notConnected
}

public struct FleetCoverage: Equatable, Sendable {
    public var fresh = 0
    public var delayed = 0
    public var stale = 0
    public var unavailable = 0
    public var neverObserved = 0
    public var notConnected = 0
    public var total: Int { fresh + delayed + stale + unavailable + neverObserved + notConnected }
    /// Servers whose latest evidence is current enough to describe now.
    public var current: Int { fresh + delayed }
    public var hasFullCurrentCoverage: Bool { total > 0 && fresh == total }
    /// A server the app is polling has no fresh reading.
    public var isMissingPolledReading: Bool { delayed + stale + unavailable + neverObserved > 0 }
    /// Newest sample age of the oldest reporting server, so historical evidence keeps its age.
    public var oldestSampleAt: Date?

    public init() {}

    mutating func add(_ state: FleetCoverageState) {
        switch state {
        case .fresh: fresh += 1
        case .delayed: delayed += 1
        case .stale: stale += 1
        case .unavailable: unavailable += 1
        case .neverObserved: neverObserved += 1
        case .notConnected: notConnected += 1
        }
    }

    mutating func merge(_ other: FleetCoverage) {
        fresh += other.fresh
        delayed += other.delayed
        stale += other.stale
        unavailable += other.unavailable
        neverObserved += other.neverObserved
        notConnected += other.notConnected
        if let theirs = other.oldestSampleAt, oldestSampleAt.map({ theirs < $0 }) ?? true {
            oldestSampleAt = theirs
        }
    }
}

public struct FleetAverage: Equatable, Sendable {
    public var sum = 0.0
    /// Servers whose current reading is in the average.
    public var contributing = 0
    /// Oldest observation time among the contributors.
    public var oldestObservedAt: Date?
    public var value: Double? { contributing > 0 ? sum / Double(contributing) : nil }

    public init() {}

    mutating func add(_ reading: FleetTimedValue) {
        sum += reading.value
        contributing += 1
        if oldestObservedAt.map({ reading.observedAt < $0 }) ?? true { oldestObservedAt = reading.observedAt }
    }

    mutating func merge(_ other: FleetAverage) {
        sum += other.sum
        contributing += other.contributing
        if let theirs = other.oldestObservedAt, oldestObservedAt.map({ theirs < $0 }) ?? true {
            oldestObservedAt = theirs
        }
    }
}

public struct FleetException: Equatable, Identifiable, Sendable {
    public enum Kind: Int, Sendable { case disk, memory, cpu, notReporting }
    public enum Severity: Int, Comparable, Sendable {
        case warning, critical
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var serverID: UUID
    public var serverName: String
    public var kind: Kind
    public var severity: Severity
    /// Percent for resource exceptions; nil for connectivity.
    public var value: Double?
    public var observedAt: Date?

    public var id: String { "\(serverID.uuidString)-\(kind.rawValue)" }
}

/// The highest of a server's current percentages.
public struct FleetWorstReading: Equatable, Sendable {
    public var kind: FleetException.Kind
    public var value: Double
}

/// A server the app is not polling, with the age of what it last read there.
public struct FleetUnpolledServer: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var lastSampleAt: Date?
    /// Nil once no reading is current: an old figure says nothing about the server now.
    public var worst: FleetWorstReading?
}

public struct FleetSummary: Equatable, Sendable {
    public var serverCount = 0
    public var coverage = FleetCoverage()
    public var cpu = FleetAverage()
    public var memory = FleetAverage()
    public var disk = FleetAverage()
    /// Confirmed exceptions, most urgent first.
    public var exceptions: [FleetException] = []
    /// Servers the app is not polling, in member order. Neutral, never an exception.
    public var notConnected: [FleetUnpolledServer] = []
    public init() {}
}

public struct FleetMember: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var groupName: String?
    public var tags: [String]
    public var isFavorite: Bool
    public init(id: UUID, name: String, groupName: String?, tags: [String] = [], isFavorite: Bool = false) {
        self.id = id
        self.name = name
        self.groupName = groupName
        self.tags = tags
        self.isFavorite = isFavorite
    }
}

public enum FleetFilter: Hashable, Sendable {
    case all, favorites, noGroup
    case group(String)
    case tag(String)
}

/// Stable identity of a group. A real group named "Ungrouped" is never the missing-group bucket.
public enum FleetGroupID: Hashable, Sendable {
    case named(String)
    case none

    public init(groupName: String?) {
        self = groupName.map(FleetGroupID.named) ?? FleetGroupID.none
    }

    /// Display order: names alphabetically, the missing-group bucket last. Names that differ only in case keep
    /// one fixed order, because the callers sort the keys of a dictionary.
    public static func precedes(_ lhs: FleetGroupID, _ rhs: FleetGroupID) -> Bool {
        switch (lhs, rhs) {
        case (.none, _): return false
        case (_, .none): return true
        case (.named(let a), .named(let b)):
            let order = a.localizedCaseInsensitiveCompare(b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
    }

    /// A real group with the name of the missing-group bucket is quoted, so that two headings never read the same.
    public var title: String {
        let missing = "No group"
        switch self {
        case .named(let name):
            return name.caseInsensitiveCompare(missing) == .orderedSame ? "Group “\(name)”" : name
        case .none: return missing
        }
    }
}

public struct FleetGroupSummary: Equatable, Identifiable, Sendable {
    public var id: FleetGroupID
    public var summary: FleetSummary
    public var title: String { id.title }
}

public struct FleetBoard: Equatable, Sendable {
    public var total: FleetSummary
    public var groups: [FleetGroupSummary]
}

public enum FleetSummaryPolicy {
    public static let warningPercent = 80.0
    public static let criticalPercent = 90.0

    /// A reading older than this no longer describes the server now. Slow readings (disk) arrive about
    /// once a minute, so the window never drops below the cached-reading limit.
    public static func confirmedWindow(pollInterval: TimeInterval) -> TimeInterval {
        max(max(1, pollInterval) * 3, MetricReadingPolicy.staleAfter)
    }

    public static func coverageState(
        _ readings: FleetLatestReadings?, now: Date, pollInterval: TimeInterval
    ) -> FleetCoverageState {
        guard let sampleAt = readings?.lastSampleAt, let readings else { return .neverObserved }
        // Dated ahead of the clock: nobody knows how old it is.
        guard !ClockPolicy.isAhead(sampleAt, of: now) else { return .stale }
        let age = max(0, now.timeIntervalSince(sampleAt))
        let state = PollingLifecyclePolicy.freshnessState(lastUpdatedAge: age, expectedInterval: pollInterval)
        switch state {
        case .stale, .unavailable:
            return .stale
        case .live, .delayed:
            let window = confirmedWindow(pollInterval: pollInterval)
            let hasCurrent = [readings.cpu, readings.memory, readings.disk]
                .contains { $0.map { isCurrent($0.observedAt, now: now, window: window) } ?? false }
            guard hasCurrent else { return .unavailable }
            return state == .live ? .fresh : .delayed
        }
    }

    private static func isCurrent(_ date: Date, now: Date, window: TimeInterval) -> Bool {
        now.timeIntervalSince(date) <= window && !ClockPolicy.isAhead(date, of: now)
    }

    /// The times around `now` for which `summarise` gives the same answer, when no reading changes. The answer
    /// depends on the time only where a reading passes a limit of `freshnessState` or the confirmed window, or where
    /// the clock reaches one that is dated ahead of it.
    static func unchangedTimes(
        _ members: [FleetMember], readings: [UUID: FleetLatestReadings], now: Date, pollInterval: TimeInterval
    ) -> ClosedRange<Date> {
        let limits = PollingLifecyclePolicy.freshnessLimits(expectedInterval: pollInterval)
        let window = confirmedWindow(pollInterval: pollInterval)
        var start = Date.distantPast
        var end = Date.distantFuture
        func note(_ date: Date?, limits: [TimeInterval]) {
            guard let date else { return }
            // The first moment at which the date counts, and the last ones before each limit.
            let counts = date.addingTimeInterval(-ClockPolicy.tolerance)
            guard !ClockPolicy.isAhead(date, of: now) else {
                end = min(end, counts.nudged(\.nextDown))
                return
            }
            start = max(start, counts)
            for limit in limits {
                let last = date.addingTimeInterval(limit)
                if now.timeIntervalSince(date) <= limit {
                    end = min(end, last)
                } else {
                    start = max(start, last.nudged(\.nextUp))
                }
            }
        }
        for latest in members.compactMap({ readings[$0.id] }) {
            note(latest.lastSampleAt, limits: [limits.live, limits.delayed])
            for reading in [latest.cpu, latest.memory, latest.disk] { note(reading?.observedAt, limits: [window]) }
        }
        return min(start, now)...max(end, now)
    }

    /// `polledServerIDs` are the servers the app is trying to poll; `nil` means all of them. Only
    /// those can be "not reporting": nobody asked the others.
    public static func summarise(
        _ members: [FleetMember], readings: [UUID: FleetLatestReadings], now: Date, pollInterval: TimeInterval,
        polledServerIDs: Set<UUID>? = nil
    ) -> FleetSummary {
        var summary = FleetSummary()
        summary.serverCount = members.count
        let window = confirmedWindow(pollInterval: pollInterval)
        func current(_ value: FleetTimedValue?) -> FleetTimedValue? {
            value.flatMap { isCurrent($0.observedAt, now: now, window: window) ? $0 : nil }
        }
        for member in members {
            let latest = readings[member.id]
            let isPolled = polledServerIDs?.contains(member.id) ?? true
            let state = isPolled
                ? coverageState(latest, now: now, pollInterval: pollInterval) : FleetCoverageState.notConnected
            summary.coverage.add(state)
            if !isPolled {
                let measured: [(kind: FleetException.Kind, reading: FleetTimedValue?)] = [
                    (.disk, current(latest?.disk)), (.memory, current(latest?.memory)), (.cpu, current(latest?.cpu)),
                ]
                let worst = measured
                    .compactMap { item in item.reading.map { FleetWorstReading(kind: item.kind, value: $0.value) } }
                    .max { $0.value < $1.value }
                summary.notConnected.append(
                    FleetUnpolledServer(
                        id: member.id, name: member.name, lastSampleAt: latest?.lastSampleAt, worst: worst))
            }
            if let sampleAt = latest?.lastSampleAt,
               summary.coverage.oldestSampleAt.map({ sampleAt < $0 }) ?? true {
                summary.coverage.oldestSampleAt = sampleAt
            }
            if state == .stale, let sampleAt = latest?.lastSampleAt {
                summary.exceptions.append(FleetException(
                    serverID: member.id, serverName: member.name, kind: .notReporting,
                    severity: .warning, value: nil,
                    observedAt: ClockPolicy.isAhead(sampleAt, of: now) ? nil : sampleAt))
            }
            guard let latest else { continue }
            for (kind, reading, average) in [
                (FleetException.Kind.cpu, current(latest.cpu), \FleetSummary.cpu),
                (.memory, current(latest.memory), \FleetSummary.memory),
                (.disk, current(latest.disk), \FleetSummary.disk),
            ] {
                guard let reading else { continue }
                summary[keyPath: average].add(reading)
                if reading.value >= warningPercent {
                    summary.exceptions.append(FleetException(
                        serverID: member.id, serverName: member.name, kind: kind,
                        severity: reading.value >= criticalPercent ? .critical : .warning,
                        value: reading.value, observedAt: reading.observedAt))
                }
            }
        }
        summary.exceptions.sort(by: ranked)
        return summary
    }

    static func ranked(_ lhs: FleetException, _ rhs: FleetException) -> Bool {
        if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
        let lv = lhs.value ?? -1, rv = rhs.value ?? -1
        if lv != rv { return lv > rv }
        if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
        return lhs.serverName.localizedCaseInsensitiveCompare(rhs.serverName) == .orderedAscending
    }

    public static func contains(_ filter: FleetFilter, _ member: FleetMember) -> Bool {
        switch filter {
        case .all: return true
        case .favorites: return member.isFavorite
        case .noGroup: return member.groupName == nil
        case .group(let name): return member.groupName == name
        case .tag(let tag): return member.tags.contains(tag)
        }
    }
}

/// Fleet membership and cached group summaries. Membership (grouping and ordering) is derived only when
/// metadata changes; a reading change drops only the cached groups that contain that server, and a cached group
/// ends when one of its readings passes a freshness limit.
public final class FleetSummaryIndex {
    private struct CacheKey: Hashable {
        var filter: FleetFilter
        var group: FleetGroupID
    }
    private struct CacheEntry {
        var summary: FleetGroupSummary
        var memberIDs: Set<UUID>
        /// The times for which the summary holds.
        var validity: ClosedRange<Date>
    }

    public private(set) var members: [FleetMember] = []
    public private(set) var membershipBuildCount = 0
    public private(set) var groupComputeCount = 0
    /// How often a whole board was put together. A group card must not add to it.
    public private(set) var boardBuildCount = 0
    private var groupOrder: [FleetGroupID] = []
    /// The place of each server in `members`.
    private var memberOrder: [UUID: Int] = [:]
    private var groupMembers: [FleetGroupID: [FleetMember]] = [:]
    private var readings: [UUID: FleetLatestReadings] = [:]
    private var cache: [CacheKey: CacheEntry] = [:]
    private var cachedPollInterval: TimeInterval = 0
    private var cachedPolledServerIDs: Set<UUID>?

    public init(members: [FleetMember] = []) {
        updateMembers(members)
    }

    /// Callers pass members in display order. Identical metadata is a no-op.
    public func updateMembers(_ new: [FleetMember]) {
        guard new != members || membershipBuildCount == 0 else { return }
        members = new
        membershipBuildCount += 1
        groupMembers = Dictionary(grouping: new) { FleetGroupID(groupName: $0.groupName) }
        groupOrder = groupMembers.keys.sorted(by: FleetGroupID.precedes)
        let known = Set(new.map(\.id))
        readings = readings.filter { known.contains($0.key) }
        cache.removeAll()
        memberOrder = Dictionary(new.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
    }

    /// Sets or clears one server's readings. Unchanged readings invalidate nothing.
    public func setReadings(_ value: FleetLatestReadings?, for id: UUID) {
        guard readings[id] != value else { return }
        readings[id] = value
        cache = cache.filter { !$0.value.memberIDs.contains(id) }
    }

    /// The groups with a server that the filter keeps, in board order. Membership alone decides this.
    public func groupIDs(filter: FleetFilter) -> [FleetGroupID] {
        groupOrder.filter { id in
            groupMembers[id]?.contains { FleetSummaryPolicy.contains(filter, $0) } ?? false
        }
    }

    /// One group as `board` would show it, without the totals and the other groups. Nil when the filter
    /// keeps none of its servers.
    public func group(
        _ id: FleetGroupID, filter: FleetFilter, now: Date, pollInterval: TimeInterval,
        polledServerIDs: Set<UUID>? = nil
    ) -> FleetGroupSummary? {
        dropCacheUnlessBuilt(for: pollInterval, polledServerIDs)
        return cachedGroup(id, filter: filter, now: now)
    }

    public func board(
        filter: FleetFilter, now: Date, pollInterval: TimeInterval, polledServerIDs: Set<UUID>? = nil
    ) -> FleetBoard {
        dropCacheUnlessBuilt(for: pollInterval, polledServerIDs)
        boardBuildCount += 1
        var total = FleetSummary()
        var groups: [FleetGroupSummary] = []
        for id in groupOrder {
            guard let group = cachedGroup(id, filter: filter, now: now) else { continue }
            groups.append(group)
            total.serverCount += group.summary.serverCount
            total.coverage.merge(group.summary.coverage)
            total.cpu.merge(group.summary.cpu)
            total.memory.merge(group.summary.memory)
            total.disk.merge(group.summary.disk)
            total.exceptions += group.summary.exceptions
            total.notConnected += group.summary.notConnected
        }
        total.exceptions.sort(by: FleetSummaryPolicy.ranked)
        // The card shows only the first few, so a favourite in the last group must not end up behind every other.
        total.notConnected.sort { memberOrder[$0.id, default: 0] < memberOrder[$1.id, default: 0] }
        return FleetBoard(total: total, groups: groups)
    }

    private func dropCacheUnlessBuilt(for pollInterval: TimeInterval, _ polledServerIDs: Set<UUID>?) {
        guard pollInterval != cachedPollInterval || polledServerIDs != cachedPolledServerIDs else { return }
        cachedPollInterval = pollInterval
        cachedPolledServerIDs = polledServerIDs
        cache.removeAll()
    }

    private func cachedGroup(_ id: FleetGroupID, filter: FleetFilter, now: Date) -> FleetGroupSummary? {
        let key = CacheKey(filter: filter, group: id)
        // Every change of membership empties the cache, so a hit needs no second look at the members.
        if let hit = cache[key], hit.validity.contains(now) { return hit.summary }
        let scoped = (groupMembers[id] ?? []).filter { FleetSummaryPolicy.contains(filter, $0) }
        guard !scoped.isEmpty else { return nil }
        groupComputeCount += 1
        let group = FleetGroupSummary(
            id: id,
            summary: FleetSummaryPolicy.summarise(
                scoped, readings: readings, now: now, pollInterval: cachedPollInterval,
                polledServerIDs: cachedPolledServerIDs))
        cache[key] = CacheEntry(
            summary: group, memberIDs: Set(scoped.map(\.id)),
            validity: FleetSummaryPolicy.unchangedTimes(
                scoped, readings: readings, now: now, pollInterval: cachedPollInterval))
        return group
    }
}

private extension Date {
    /// The moment next to this one, in the direction of `step`.
    func nudged(_ step: (TimeInterval) -> TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: step(timeIntervalSinceReferenceDate))
    }
}
