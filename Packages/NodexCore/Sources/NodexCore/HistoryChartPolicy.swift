import Foundation

/// One timestamped chart reading.
public struct ChartSample: Equatable, Sendable {
    public let date: Date
    public let value: Double
    public init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

/// A displayed point and the unbroken line segment it belongs to.
public struct ChartPlotPoint: Equatable, Sendable, Identifiable {
    public let id: Int
    public let date: Date
    public let value: Double
    public let segment: Int
    /// True when the segment holds one observation, which needs a visible point rather than a line.
    public let isIsolated: Bool
}

/// Shared chart convention for History and the CPU detail trend: real timestamps, breaks at missing
/// coverage, and display reduction that keeps endpoints and chronological extrema.
public enum ChartSeriesPolicy {
    public static let defaultBudget = 360

    /// Finite samples in time order, reduced to about `budget` points and split into gap segments.
    public static func plot(_ samples: [ChartSample], budget: Int = defaultBudget,
                            maxGap: TimeInterval = ChartGapPolicy.maxGap) -> [ChartPlotPoint] {
        let finite = ordered(samples.filter { $0.value.isFinite })
        guard !finite.isEmpty else { return [] }
        let ids = ChartGapPolicy.segments(for: finite.map(\.date), maxGap: maxGap)
        var groups: [[ChartSample]] = Array(repeating: [], count: (ids.last ?? 0) + 1)
        for (index, sample) in finite.enumerated() { groups[ids[index]].append(sample) }

        var result: [ChartPlotPoint] = []
        for (segment, group) in groups.enumerated() {
            let share = finite.count <= budget ? group.count
                : max(2, budget * group.count / finite.count)
            let kept = reduce(group, budget: share)
            for sample in kept {
                result.append(ChartPlotPoint(id: result.count, date: sample.date, value: sample.value,
                                             segment: segment, isIsolated: group.count == 1))
            }
        }
        return result
    }

    /// Time order without a sort when the samples already are (the normal case for stored history).
    static func ordered(_ samples: [ChartSample]) -> [ChartSample] {
        HistoryOrdering.isOrdered(samples, by: \.date) ? samples : samples.sorted { $0.date < $1.date }
    }

    /// Keeps first, last and the minimum and maximum of each bucket, in time order.
    public static func reduce(_ samples: [ChartSample], budget: Int) -> [ChartSample] {
        guard budget >= 2, samples.count > budget else { return samples }
        let interior = Array(samples[1..<(samples.count - 1)])
        let buckets = max(1, (budget - 2) / 2)
        var kept: [ChartSample] = [samples[0]]
        for bucket in 0..<buckets {
            let lower = bucket * interior.count / buckets
            let upper = (bucket + 1) * interior.count / buckets
            guard lower < upper else { continue }
            let slice = interior[lower..<upper]
            var lo = slice.startIndex, hi = slice.startIndex
            for index in slice.indices {
                if interior[index].value < interior[lo].value { lo = index }
                if interior[index].value > interior[hi].value { hi = index }
            }
            for index in Set([lo, hi]).sorted() { kept.append(interior[index]) }
        }
        kept.append(samples[samples.count - 1])
        return kept
    }

    /// Drops samples older than `window` before `now`, and caps the count, for an in-memory buffer. Samples from
    /// after `now` were taken before the clock was set back, so they go as well.
    public static func retained(_ samples: [ChartSample], now: Date, window: TimeInterval,
                                maxCount: Int) -> [ChartSample] {
        var result = samples.filter { $0.date <= now && now.timeIntervalSince($0.date) <= window }
        if result.count > maxCount { result.removeFirst(result.count - maxCount) }
        return result
    }
}

/// Averages for unevenly spaced samples: rows are written more often while values move, and older history is
/// thinned, so a plain mean would over-weight busy minutes and the newest day.
public enum HistoryAveraging {
    /// Each sample covers half the gap to each neighbour, each half capped so a polling gap does not stretch
    /// one sample over hours.
    public static let maxHalfGap: TimeInterval = 10 * 60

    /// Time-weighted mean of the finite values; nil when there are none.
    public static func timeWeightedMean(_ samples: [ChartSample]) -> Double? {
        // Ties on the timestamp are ordered by value so the mean does not depend on the input order.
        let finite = samples.filter { $0.value.isFinite }.sorted {
            $0.date == $1.date ? $0.value < $1.value : $0.date < $1.date
        }
        guard !finite.isEmpty else { return nil }
        var weightedSum = 0.0
        var totalWeight = 0.0
        for (index, sample) in finite.enumerated() {
            var weight = 0.0
            if index > 0 {
                weight += min(sample.date.timeIntervalSince(finite[index - 1].date) / 2, maxHalfGap)
            }
            if index + 1 < finite.count {
                weight += min(finite[index + 1].date.timeIntervalSince(sample.date) / 2, maxHalfGap)
            }
            weightedSum += sample.value * weight
            totalWeight += weight
        }
        if totalWeight > 0 { return weightedSum / totalWeight }
        return finite.map(\.value).reduce(0, +) / Double(finite.count)
    }
}

/// Compact numbers shown for a populated series.
public struct HistorySeriesSummary: Equatable, Sendable {
    public let latest: ChartSample
    public let average: Double
    public let peak: Double
    public let count: Int

    /// `averaging` are the samples the average is taken from, when not every sample may count.
    public init?(_ samples: [ChartSample], averaging: [ChartSample]? = nil) {
        let finite = ChartSeriesPolicy.ordered(samples.filter { $0.value.isFinite })
        guard let last = finite.last,
              let mean = HistoryAveraging.timeWeightedMean(averaging ?? finite) else { return nil }
        latest = last
        average = mean
        peak = finite.map(\.value).max() ?? last.value
        count = finite.count
    }

    /// Whether the latest reading is clearly older than the end of the period (a sparse series).
    public func isOlder(than periodEnd: Date, tolerance: TimeInterval = ChartGapPolicy.maxGap) -> Bool {
        periodEnd.timeIntervalSince(latest.date) > tolerance
    }
}

public enum HistoryPeriodPolicy {
    /// Hour, day and week labels used everywhere: 1h, 24h, 7d.
    public static func shortLabel(hours: Int) -> String {
        if hours >= 24, hours % 24 == 0, hours != 24 { return "\(hours / 24)d" }
        return "\(hours)h"
    }

    public static func longLabel(hours: Int) -> String {
        if hours == 1 { return "hour" }
        if hours == 24 { return "24 hours" }
        if hours % 24 == 0 { return "\(hours / 24) days" }
        return "\(hours) hours"
    }

    /// One explanation for a period with no readings.
    public static func emptyExplanation(serverName: String, hours: Int, isRecording: Bool) -> String {
        let period = hours == 1 ? "the last hour" : "the last \(longLabel(hours: hours))"
        let tail = isRecording
            ? "Readings appear here as Nodex polls this server."
            : "Recording is off, so nothing is being stored."
        return "No readings for \(serverName) in \(period). \(tail)"
    }

    /// Instead of `emptyExplanation` when the store did not answer: nobody knows whether there are readings.
    public static func unreadableExplanation(serverName: String) -> String {
        "The stored readings of \(serverName) could not be read. Nothing was deleted. Nodex tries again every minute."
    }
}

public enum ChartTimeAxisPolicy {
    /// Dates are needed when the domain crosses a calendar day or spans more than a day.
    public static func includesDate(start: Date, end: Date, calendar: Calendar = .current) -> Bool {
        end.timeIntervalSince(start) > 24 * 3600 || !calendar.isDate(start, inSameDayAs: end)
    }

    /// Fewer ticks for narrow charts and for labels that carry a date, so labels do not overlap.
    public static func tickCount(width: Double, includesDate: Bool) -> Int {
        let labelWidth: Double = includesDate ? 96 : 56
        return max(2, min(6, Int(width / labelWidth)))
    }
}

/// Identifies one requested CSV export so a finished file is only shown for the request that made it.
public struct HistoryExportRequest: Equatable, Sendable {
    public let serverID: UUID
    public let hours: Int
    public init(serverID: UUID, hours: Int) {
        self.serverID = serverID
        self.hours = hours
    }
}
