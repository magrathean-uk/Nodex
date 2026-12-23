import Foundation

// MARK: - Schema

/// Legacy cache field retained so existing widget snapshots continue to decode.
/// Widget visibility no longer depends on this value.
public enum HealthWidgetAccess: Codable, Equatable, Sendable {
    case unknown
    case inactive
    case lifetime
    case until(Date)

    private enum CodingKeys: String, CodingKey { case kind, until }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "unknown": self = .unknown
        case "inactive": self = .inactive
        case "lifetime": self = .lifetime
        case "until": self = .until(try c.decode(Date.self, forKey: .until))
        case let other:
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: c, debugDescription: "Unknown access kind \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unknown: try c.encode("unknown", forKey: .kind)
        case .inactive: try c.encode("inactive", forKey: .kind)
        case .lifetime: try c.encode("lifetime", forKey: .kind)
        case .until(let date):
            try c.encode("until", forKey: .kind)
            try c.encode(date, forKey: .until)
        }
    }
}

/// Coarse per-server result. Ordered by precedence: unreachable is the worst.
public enum HealthWidgetStatus: String, Codable, CaseIterable, Comparable, Sendable {
    case clear
    case info
    case warning
    case critical
    case unreachable

    private var rank: Int {
        switch self {
        case .clear: return 0
        case .info: return 1
        case .warning: return 2
        case .critical: return 3
        case .unreachable: return 4
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// One server's last completed background result. Deliberately holds no name, host,
/// address, URL, username, rule text or command output: the file sits outside the
/// Keychain and is readable by the widget extension.
public struct HealthWidgetRow: Codable, Equatable, Sendable {
    public var serverID: UUID
    public var checkedAt: Date
    public var status: HealthWidgetStatus
    /// Some rules were skipped, facts were missing or no rule is on, so "clear" is not a full answer.
    public var partial: Bool
    /// The worst known status among the rules this check skipped: a fault that was firing and has
    /// not been measured since. `nil` when none is known, and in files written before it was kept.
    public var notRechecked: HealthWidgetStatus?
    /// When the `notRechecked` fault was last measured; `nil` when that is not known.
    public var notRecheckedSince: Date?

    public init(
        serverID: UUID, checkedAt: Date, status: HealthWidgetStatus, partial: Bool,
        notRechecked: HealthWidgetStatus? = nil, notRecheckedSince: Date? = nil
    ) {
        self.serverID = serverID
        self.checkedAt = checkedAt
        self.status = status
        self.partial = partial
        self.notRechecked = notRechecked
        self.notRecheckedSince = notRecheckedSince
    }

    /// Maps one completed background evaluation (`BackgroundCheckEvaluator.evaluate`
    /// output plus the probe outcome) to a row. Unreachable outranks every finding;
    /// otherwise the worst finding severity wins and no findings means clear.
    /// Skipped rules make the row partial; known failures still count. `firing` is the alert state
    /// after this check: a skipped rule that is still firing there is kept as `notRechecked`, and so is a
    /// refused sign-in when `signIn` says that none was tried. With no rule switched on only the connection
    /// was tested, which is no full answer either.
    public static func make(
        serverID: UUID,
        checkedAt: Date,
        outcome: BackgroundProbeOutcome,
        findings: [HealthFinding],
        skippedRuleIDs: Set<UUID>,
        firing: [String: FiringAlert] = [:],
        hasEnabledRules: Bool = true,
        signIn: BackgroundSignInOutcome = .accepted
    ) -> HealthWidgetRow {
        var status = findings.map { Self.status(for: $0.severity) }.max() ?? .clear
        if !outcome.sshReachable { status = .unreachable }
        let unjudged = skippedRuleIDs.union(signIn.unjudgedRuleIDs)
        let notRechecked = firing.values
            .filter { unjudged.contains($0.ruleID) }
            .map { Self.status(for: $0.severity) }.max()
        return HealthWidgetRow(
            serverID: serverID, checkedAt: checkedAt, status: status,
            partial: !skippedRuleIDs.isEmpty || !hasEnabledRules,
            notRechecked: notRechecked)
    }

    private static func status(for severity: HealthRuleSeverity) -> HealthWidgetStatus {
        switch severity {
        case .info: return .info
        case .warning: return .warning
        case .critical: return .critical
        }
    }

    /// Dates `notRechecked` from the row this one replaces: the time that row already carried for a
    /// fault this severe, or its own check when it carried only milder ones, so that check measured
    /// the fault. Otherwise the time stays unknown: a worse fault's time says nothing about this one,
    /// and an unreachable check measured no rule (the alert state can be raised in the foreground since).
    public func keepingMeasuredTime(from previous: HealthWidgetRow) -> HealthWidgetRow {
        guard let notRechecked else { return self }
        var row = self
        if previous.notRechecked == notRechecked {
            row.notRecheckedSince = previous.notRecheckedSince
        } else if previous.status != .unreachable, (previous.notRechecked ?? .clear) < notRechecked,
            previous.status >= notRechecked {
            row.notRecheckedSince = previous.checkedAt
        }
        return row
    }
}

/// The versioned file shared with the widget extension. Reading anything but a
/// well-formed current-version file yields `nil` (unavailable), never a partial snapshot.
public struct HealthWidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var access: HealthWidgetAccess
    public var rows: [HealthWidgetRow]
    /// How many servers are opted in to background checks. A count only, never names. `nil`
    /// in files written before coverage was recorded: coverage is then unknown.
    public var expectedServerCount: Int?

    public init(access: HealthWidgetAccess, rows: [HealthWidgetRow], expectedServerCount: Int? = nil) {
        self.schemaVersion = Self.currentSchemaVersion
        self.access = access
        self.rows = rows
        self.expectedServerCount = expectedServerCount
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, access, rows, expectedServerCount }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The version is read first: a future schema may reshape everything else.
        let version = try c.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion, in: c, debugDescription: "Unsupported schema version \(version)")
        }
        let rows = try c.decode([HealthWidgetRow].self, forKey: .rows)
        guard Set(rows.map(\.serverID)).count == rows.count else {
            throw DecodingError.dataCorruptedError(
                forKey: .rows, in: c, debugDescription: "Duplicate server rows")
        }
        self.schemaVersion = version
        self.access = try c.decode(HealthWidgetAccess.self, forKey: .access)
        self.rows = rows
        self.expectedServerCount = try c.decodeIfPresent(Int.self, forKey: .expectedServerCount).map { max($0, 0) }
    }

    public func encode() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// `nil` means unavailable: corrupt bytes, an unknown version, an unknown enum
    /// value or a duplicate row anywhere in the file.
    public static func decode(_ data: Data) -> HealthWidgetSnapshot? {
        try? JSONDecoder().decode(HealthWidgetSnapshot.self, from: data)
    }
}

// MARK: - Summary

/// What the widget shows, computed from a snapshot at an instant. Pure.
public struct HealthWidgetSummary: Equatable, Sendable {
    public enum Display: Equatable, Sendable {
        /// No readable snapshot.
        case unavailable
        case empty
        /// Servers are opted in but none has a stored row yet.
        case unchecked
        /// Every expected server has a fresh, complete, clear row.
        case allClear
        /// Rows exist but none is fresh: the data is too old to state a status.
        case stale
        /// At least one fresh row; the worst fresh status. `.clear` here means
        /// clear but incomplete (partial or stale rows alongside).
        case attention(HealthWidgetStatus)
    }

    public static let defaultStaleAfter: TimeInterval = 60 * 60

    public let display: Display
    public let staleCount: Int
    public let partialCount: Int
    /// Opted-in servers with no row at all. Zero when coverage is unknown.
    public let uncheckedCount: Int
    /// `false` for an older snapshot that did not record the expected count.
    public let coverageKnown: Bool
    /// The newest `checkedAt` among the rows, for a "last checked" age. Dates ahead of the clock do not count.
    public let latestCheckedAt: Date?
    public let worstFreshStatus: HealthWidgetStatus?
    /// The worst fault that is known but not confirmed by a fresh check: kept by a check that skipped
    /// its rule, or found by a check that is now stale. Never `.clear`.
    public let worstUnconfirmedStatus: HealthWidgetStatus?
    /// Servers whose worst unconfirmed fault is `worstUnconfirmedStatus`.
    public let unconfirmedCount: Int
    /// When the oldest of those was last measured; `nil` when any of the times is unknown.
    public let unconfirmedSince: Date?
    private let freshCounts: [HealthWidgetStatus: Int]
    private let snapshot: HealthWidgetSnapshot?
    private let staleAfter: TimeInterval

    public func freshCount(_ status: HealthWidgetStatus) -> Int { freshCounts[status] ?? 0 }

    /// A row is stale once its age reaches `staleAfter`: exactly at the threshold it is
    /// stale, one instant earlier it is fresh. A `checkedAt` ahead of the clock is stale too: it was written
    /// under a wrong date, so its age is unknown.
    private static func isStale(_ row: HealthWidgetRow, now: Date, staleAfter: TimeInterval) -> Bool {
        now >= row.checkedAt.addingTimeInterval(staleAfter) || ClockPolicy.isAhead(row.checkedAt, of: now)
    }

    private static func unconfirmed(
        _ row: HealthWidgetRow, isStale: Bool, now: Date
    ) -> (status: HealthWidgetStatus, since: Date?)? {
        if isStale, row.status != .clear, row.status >= (row.notRechecked ?? .clear) {
            return (row.status, ClockPolicy.isAhead(row.checkedAt, of: now) ? nil : row.checkedAt)
        }
        guard let status = row.notRechecked, status != .clear else { return nil }
        return (status, row.notRecheckedSince)
    }

    public init(snapshot: HealthWidgetSnapshot?, now: Date, staleAfter: TimeInterval = defaultStaleAfter) {
        self.snapshot = snapshot
        self.staleAfter = staleAfter
        let rows = snapshot?.rows ?? []
        var counts: [HealthWidgetStatus: Int] = [:]
        var stale = 0
        var partial = 0
        var unconfirmed: [(status: HealthWidgetStatus, since: Date?)] = []
        for row in rows {
            if row.partial { partial += 1 }
            let isStale = Self.isStale(row, now: now, staleAfter: staleAfter)
            if let fault = Self.unconfirmed(row, isStale: isStale, now: now) { unconfirmed.append(fault) }
            if isStale {
                stale += 1
            } else {
                counts[row.status, default: 0] += 1
            }
        }
        let worst = counts.keys.max()
        let expected = snapshot?.expectedServerCount
        coverageKnown = expected != nil
        uncheckedCount = max((expected ?? 0) - rows.count, 0)
        latestCheckedAt = rows.map(\.checkedAt).filter { !ClockPolicy.isAhead($0, of: now) }.max()
        freshCounts = counts
        staleCount = stale
        partialCount = partial
        worstFreshStatus = worst
        let worstUnconfirmed = unconfirmed.map { $0.status }.max()
        let since = unconfirmed.filter { $0.status == worstUnconfirmed }.map { $0.since }
        worstUnconfirmedStatus = worstUnconfirmed
        unconfirmedCount = since.count
        unconfirmedSince = since.contains(nil) ? nil : since.compactMap { $0 }.min()

        guard snapshot != nil else {
            display = .unavailable
            return
        }
        if rows.isEmpty {
            display = uncheckedCount > 0 ? .unchecked : .empty
        } else if let worst {
            let complete = stale == 0 && partial == 0 && uncheckedCount == 0 && coverageKnown
            display = (complete && worst == .clear) ? .allClear : .attention(worst)
        } else {
            display = .stale
        }
    }

    /// The earliest instant strictly after `now` at which the display or its counts can
    /// change as a row turns stale. `nil` when nothing will change.
    public func nextBoundary(after now: Date) -> Date? {
        guard let snapshot else { return nil }
        let candidates = snapshot.rows.map { $0.checkedAt.addingTimeInterval(staleAfter) }
        return candidates.filter { $0 > now }.min()
    }
}

// MARK: - Timeline plan

/// Which instants a widget timeline needs entries for, and when to reload. Pure.
public struct HealthWidgetTimelinePlan: Equatable, Sendable {
    /// Entry dates: `now` first, strictly increasing.
    public let dates: [Date]
    /// Reload at this instant; `nil` means no boundary remains.
    public let reloadAfter: Date?

    /// Expiry instants are gathered once, de-duplicated and ordered; only the slots needed
    /// plus the next boundary are kept. `reloadAfter` is the first boundary left without an
    /// entry, so no row is shown fresh past its boundary.
    public static func make(
        snapshot: HealthWidgetSnapshot?, now: Date, limit: Int,
        staleAfter: TimeInterval = HealthWidgetSummary.defaultStaleAfter
    ) -> HealthWidgetTimelinePlan {
        let boundaries = Set((snapshot?.rows ?? []).map { $0.checkedAt.addingTimeInterval(staleAfter) })
            .filter { $0 > now }.sorted()
        let slots = max(limit, 1) - 1  // beyond the entry at `now`
        if boundaries.count <= slots {
            return HealthWidgetTimelinePlan(dates: [now] + boundaries, reloadAfter: nil)
        }
        return HealthWidgetTimelinePlan(
            dates: [now] + boundaries.prefix(slots), reloadAfter: boundaries[slots])
    }
}

/// Which opted-in servers a short background run should reach first, so a run that
/// runs out of budget does not always skip the same ones (`BackgroundRunQueue`). Pure.
public enum BackgroundCheckOrder {
    /// Never-checked servers first, then least recently checked; ties break by identifier
    /// so the order is stable.
    public static func order(_ ids: [UUID], lastCheckedAt: [UUID: Date]) -> [UUID] {
        ids.sorted { a, b in
            let da = lastCheckedAt[a] ?? .distantPast, db = lastCheckedAt[b] ?? .distantPast
            return da != db ? da < db : a.uuidString < b.uuidString
        }
    }
}
