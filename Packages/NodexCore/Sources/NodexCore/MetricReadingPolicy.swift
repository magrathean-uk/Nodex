import Foundation

/// Which persisted fields of a history sample carry no measurement. An empty set (or a row written before
/// this existed) means every field was measured, so old rows keep their meaning.
public struct MetricFieldSet: OptionSet, Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let cpu = MetricFieldSet(rawValue: 1 << 0)
    public static let memory = MetricFieldSet(rawValue: 1 << 1)
    public static let disk = MetricFieldSet(rawValue: 1 << 2)
    public static let network = MetricFieldSet(rawValue: 1 << 3)
}

/// How one reading is shown: a number, or the reason there is no fresh number.
public enum ReadingDisplay: Equatable, Sendable {
    /// Measured in the current poll (a genuine zero is still `.value(0)`).
    case value(Double)
    /// Needs a second counter sample (CPU, network rates) or a first poll.
    case waiting
    /// Asked for and not obtainable.
    case unavailable
    /// A cached reading from `observedAt`, not measured again since.
    case stale(Double, observedAt: Date)
    /// Confirmed absent (for example a host with no swap).
    case absent
}

/// What one poll contributes to a history row. A field is nil when it was not measured in that poll.
public struct PolledReadings: Equatable, Sendable {
    public var cpu: Double?
    public var memory: Double?
    public var disk: Double?
    public var diskObservedAt: Date?
    public var temperature: Double?
    public var temperatureObservedAt: Date?
    public var unavailable: MetricFieldSet
}

public enum MetricReadingPolicy {
    /// A cached slow reading older than this is shown as stale.
    public static let staleAfter: TimeInterval = 5 * 60

    public static func percent(used: Int64, total: Int64) -> Double? {
        guard total > 0, used >= 0 else { return nil }
        return Double(used) / Double(total) * 100
    }

    /// `cpu` is nil while no earlier counter sample exists. `freshRoot` is the root volume only when this
    /// poll measured it (the core poll does not), and `freshTemperature` only when this poll read it.
    public static func polledReadings(
        now: Date,
        cpu: Double?,
        memoryUsed: Int64,
        memoryTotal: Int64,
        freshRoot: (used: Int64, total: Int64)?,
        freshTemperature: Double?
    ) -> PolledReadings {
        var missing: MetricFieldSet = []
        let cpuValue = cpu.flatMap { $0.isFinite ? $0 : nil }
        if cpuValue == nil { missing.insert(.cpu) }
        let memory = percent(used: memoryUsed, total: memoryTotal)
        if memory == nil { missing.insert(.memory) }
        let disk = freshRoot.flatMap { percent(used: $0.used, total: $0.total) }
        if disk == nil { missing.insert(.disk) }
        let temperature = freshTemperature.flatMap { $0.isFinite ? $0 : nil }
        return PolledReadings(
            cpu: cpuValue,
            memory: memory,
            disk: disk,
            diskObservedAt: disk == nil ? nil : now,
            temperature: temperature,
            temperatureObservedAt: temperature == nil ? nil : now,
            unavailable: missing
        )
    }

    public static func cpu(percent: Double, isWaiting: Bool) -> ReadingDisplay {
        if isWaiting { return .waiting }
        return percent.isFinite ? .value(percent) : .unavailable
    }

    public static func memory(used: Int64, total: Int64) -> ReadingDisplay {
        percent(used: used, total: total).map { .value($0) } ?? .waiting
    }

    /// Root disk comes from the slower capacity poll. With no observation time the reading is fresh.
    public static func rootDisk(
        used: Int64, total: Int64, observedAt: Date?, now: Date, staleAfter: TimeInterval = staleAfter
    ) -> ReadingDisplay {
        guard let value = percent(used: used, total: total) else { return .waiting }
        if let observedAt, now.timeIntervalSince(observedAt) > staleAfter {
            return .stale(value, observedAt: observedAt)
        }
        return .value(value)
    }

    /// Swap is absent only once memory has been measured and reports no swap.
    public static func swap(used: Int64, total: Int64, memoryMeasured: Bool) -> ReadingDisplay {
        guard memoryMeasured else { return .waiting }
        guard total > 0 else { return .absent }
        return percent(used: used, total: total).map { .value($0) } ?? .unavailable
    }

    /// Mean of the readings that exist; nil when none do, so a fleet never shows a false zero.
    public static func mean(_ values: [Double?]) -> Double? {
        let present = values.compactMap { $0 }.filter(\.isFinite)
        guard !present.isEmpty else { return nil }
        return present.reduce(0, +) / Double(present.count)
    }
}

/// Splits a chart series where readings are missing for too long, so History shows a gap instead of a
/// line drawn across (or down to) a period nobody measured. Slow readings such as root disk arrive about
/// once a minute, so the threshold is far above one poll.
public enum ChartGapPolicy {
    public static let maxGap: TimeInterval = 15 * 60

    /// A segment number for each date (ascending order assumed); it increments across a gap larger than `maxGap`.
    public static func segments(for dates: [Date], maxGap: TimeInterval = maxGap) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(dates.count)
        var segment = 0
        for (index, date) in dates.enumerated() {
            if index > 0, date.timeIntervalSince(dates[index - 1]) > maxGap { segment += 1 }
            result.append(segment)
        }
        return result
    }
}
