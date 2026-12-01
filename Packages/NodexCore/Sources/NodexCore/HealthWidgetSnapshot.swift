import Foundation

// MARK: - Schema

/// What the widget extension may know about the user's Full Access entitlement.
/// The app resolves it and publishes it; the extension only checks the clock.
public enum HealthWidgetAccess: Codable, Equatable, Sendable {
    case unknown
    case inactive
    case lifetime
    case until(Date)

    /// `until` is active strictly before its date; at the date itself it is over.
    public func isActive(at now: Date) -> Bool {
        switch self {
        case .unknown, .inactive: return false
        case .lifetime: return true
        case .until(let date): return now < date
        }
    }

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
    /// Some rules were skipped or facts were missing, so "clear" is not a full answer.
    public var partial: Bool

    public init(serverID: UUID, checkedAt: Date, status: HealthWidgetStatus, partial: Bool) {
        self.serverID = serverID
        self.checkedAt = checkedAt
        self.status = status
        self.partial = partial
    }

    /// Maps one completed background evaluation (`BackgroundCheckEvaluator.evaluate`
    /// output plus the probe outcome) to a row. Unreachable outranks every finding;
    /// otherwise the worst finding severity wins and no findings means clear.
    /// Skipped rules make the row partial; known failures still count.
    public static func make(
        serverID: UUID,
        checkedAt: Date,
        outcome: BackgroundProbeOutcome,
        findings: [HealthFinding],
        skippedRuleIDs: Set<UUID>
    ) -> HealthWidgetRow {
        var status = HealthWidgetStatus.clear
        for finding in findings {
            let candidate: HealthWidgetStatus
            switch finding.severity {
            case .info: candidate = .info
            case .warning: candidate = .warning
            case .critical: candidate = .critical
            }
            status = max(status, candidate)
        }
        if !outcome.sshReachable { status = .unreachable }
        return HealthWidgetRow(
            serverID: serverID, checkedAt: checkedAt, status: status, partial: !skippedRuleIDs.isEmpty)
    }
}

/// The versioned file shared with the widget extension. Reading anything but a
/// well-formed current-version file yields `nil` (unavailable), never a partial snapshot.
public struct HealthWidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var access: HealthWidgetAccess
    public var rows: [HealthWidgetRow]

    public init(access: HealthWidgetAccess, rows: [HealthWidgetRow]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.access = access
        self.rows = rows
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, access, rows }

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
        /// Access not active at `now`: show no health.
        case locked
        case empty
        /// Every row fresh, complete and clear.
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
    public let worstFreshStatus: HealthWidgetStatus?
    private let freshCounts: [HealthWidgetStatus: Int]
    private let snapshot: HealthWidgetSnapshot?
    private let staleAfter: TimeInterval

    public func freshCount(_ status: HealthWidgetStatus) -> Int { freshCounts[status] ?? 0 }

    /// A row is stale once its age reaches `staleAfter`: exactly at the threshold it is
    /// stale, one instant earlier it is fresh. A `checkedAt` in the future counts as fresh.
    private static func isStale(_ row: HealthWidgetRow, now: Date, staleAfter: TimeInterval) -> Bool {
        now >= row.checkedAt.addingTimeInterval(staleAfter)
    }

    public init(snapshot: HealthWidgetSnapshot?, now: Date, staleAfter: TimeInterval = defaultStaleAfter) {
        self.snapshot = snapshot
        self.staleAfter = staleAfter
        let rows = snapshot?.rows ?? []
        var counts: [HealthWidgetStatus: Int] = [:]
        var stale = 0
        var partial = 0
        for row in rows {
            if row.partial { partial += 1 }
            if Self.isStale(row, now: now, staleAfter: staleAfter) {
                stale += 1
            } else {
                counts[row.status, default: 0] += 1
            }
        }
        let worst = counts.keys.max()
        freshCounts = counts
        staleCount = stale
        partialCount = partial
        worstFreshStatus = worst

        guard let snapshot else {
            display = .unavailable
            return
        }
        if !snapshot.access.isActive(at: now) {
            display = .locked
        } else if rows.isEmpty {
            display = .empty
        } else if let worst {
            display = (stale == 0 && partial == 0 && worst == .clear) ? .allClear : .attention(worst)
        } else {
            display = .stale
        }
    }

    /// The earliest instant strictly after `now` at which the display or its counts can
    /// change: a row turning stale or the access ending. `nil` when nothing will change
    /// (including while locked, since a locked widget shows no health).
    public func nextBoundary(after now: Date) -> Date? {
        guard let snapshot, snapshot.access.isActive(at: now) else { return nil }
        var candidates = snapshot.rows.map { $0.checkedAt.addingTimeInterval(staleAfter) }
        if case .until(let date) = snapshot.access { candidates.append(date) }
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

    /// Every boundary NodexCore reports is walked, then the cap is applied. When access
    /// ends (`until` still ahead) the locked entry at that date is always kept: it takes
    /// a slot and freshness entries are trimmed instead (the cap is raised to 2 if lower).
    /// `reloadAfter` is the first boundary left without an entry, so no row is shown
    /// fresh past its boundary.
    public static func make(snapshot: HealthWidgetSnapshot?, now: Date, limit: Int) -> HealthWidgetTimelinePlan {
        var boundaries: [Date] = []
        var at = now
        while let next = HealthWidgetSummary(snapshot: snapshot, now: at).nextBoundary(after: at) {
            boundaries.append(next)
            at = next
        }
        var expiry: Date?
        if case .until(let date)? = snapshot?.access, date > now { expiry = date }
        let slots = max(limit, expiry == nil ? 1 : 2) - 1  // beyond the entry at `now`
        if boundaries.count <= slots {
            return HealthWidgetTimelinePlan(dates: [now] + boundaries, reloadAfter: nil)
        }
        if let expiry {
            let freshness = Array(boundaries.dropLast().prefix(slots - 1))  // the last boundary is expiry
            let omitted = boundaries.dropLast().dropFirst(freshness.count).first
            return HealthWidgetTimelinePlan(dates: [now] + freshness + [expiry], reloadAfter: omitted)
        }
        return HealthWidgetTimelinePlan(
            dates: [now] + boundaries.prefix(slots), reloadAfter: boundaries[slots])
    }
}
