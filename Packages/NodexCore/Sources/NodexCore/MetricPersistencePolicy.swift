import Foundation

public struct MetricPersistenceSnapshot: Equatable, Sendable {
    public var cpuUsage: Double
    public var memoryUsage: Double
    public var diskUsage: Double
    public var networkRxBytes: Int64
    public var networkTxBytes: Int64

    public init(
        cpuUsage: Double,
        memoryUsage: Double,
        diskUsage: Double,
        networkRxBytes: Int64,
        networkTxBytes: Int64
    ) {
        self.cpuUsage = cpuUsage
        self.memoryUsage = memoryUsage
        self.diskUsage = diskUsage
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
    }
}

public enum MetricPersistencePolicy {
    public static func shouldPersist(
        now: Date,
        lastPersistedAt: Date?,
        current: MetricPersistenceSnapshot,
        previous: MetricPersistenceSnapshot?,
        minimumInterval: TimeInterval = 10,
        forceInterval: TimeInterval = 60,
        percentDelta: Double = 2.0
    ) -> Bool {
        guard current.cpuUsage.isFinite, current.memoryUsage.isFinite, current.diskUsage.isFinite else {
            return false
        }
        // After the clock was set back, a last row dated ahead of it would hold every new one off until then.
        guard let lastPersistedAt, !ClockPolicy.isAhead(lastPersistedAt, of: now) else { return true }
        let age = now.timeIntervalSince(lastPersistedAt)
        guard age >= minimumInterval else { return false }
        guard let previous else { return true }
        if age >= forceInterval { return true }
        return abs(current.cpuUsage - previous.cpuUsage) >= percentDelta
            || abs(current.memoryUsage - previous.memoryUsage) >= percentDelta
            || abs(current.diskUsage - previous.diskUsage) >= percentDelta
    }
}

/// How long and how finely metric history is kept: everything from the newest 24 hours, then for each
/// 5 minute window out to 7 days the first sample of each reading and, when a reading rose clearly above
/// that one, its highest sample. Nothing older is kept.
public enum HistoryRetentionPolicy {
    public static let fullResolutionWindow: TimeInterval = 24 * 60 * 60
    public static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    public static let thinningInterval: TimeInterval = 5 * 60
    /// A window's highest sample is kept only when it is this far above the first one, so a quiet server
    /// adds no rows. A smaller rise is also too small to be recorded early by `MetricPersistencePolicy`.
    public static let peakRise = 2.0

    /// Indices of the observations to keep, for observations ordered oldest first. No observation is ever
    /// rewritten, and applying this twice changes nothing.
    public static func retainedIndices(_ observations: [HistoryObservation], now: Date) -> [Int] {
        let oldest = now.addingTimeInterval(-maxAge)
        let dayStart = now.addingTimeInterval(-fullResolutionWindow)
        var kept: [Int] = []
        kept.reserveCapacity(observations.count)
        var index = 0
        while index < observations.count, observations[index].timestamp < oldest { index += 1 }
        while index < observations.count, observations[index].timestamp < dayStart {
            let start = index
            let current = window(of: observations[start].timestamp)
            repeat { index += 1 } while index < observations.count
                && observations[index].timestamp < dayStart
                && window(of: observations[index].timestamp) == current
            if index - start > 1 {
                kept.append(contentsOf: thinned(observations, in: start..<index))
            } else if hasReading(observations[start]) {
                kept.append(start)
            }
        }
        kept.append(contentsOf: index..<observations.count)
        return kept
    }

    /// The samples an average is taken from, ordered oldest first. A kept peak shows how high a reading rose,
    /// not how long, so for thinned time only the first sample of each window counts.
    public static func averagingSamples(_ samples: [ChartSample], now: Date) -> [ChartSample] {
        let dayStart = now.addingTimeInterval(-fullResolutionWindow)
        var lastWindow: Int64?
        return samples.filter { sample in
            guard sample.value.isFinite else { return false }
            guard sample.date < dayStart else { return true }
            let current = window(of: sample.date)
            defer { lastWindow = current }
            return current != lastWindow
        }
    }

    private static func window(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / thinningInterval).rounded(.down))
    }

    private static func hasReading(_ observation: HistoryObservation) -> Bool {
        HistoryMetric.allCases.contains { $0.value(in: observation)?.isFinite == true }
            || observation.networkRx != nil || observation.networkTx != nil
    }

    private static func thinned(_ observations: [HistoryObservation], in range: Range<Int>) -> [Int] {
        var kept: Set<Int> = []
        for metric in HistoryMetric.allCases {
            var first: Double?
            var peak: (index: Int, value: Double)?
            for index in range {
                guard let value = metric.value(in: observations[index]), value.isFinite else { continue }
                if first == nil {
                    first = value
                    kept.insert(index)
                }
                if peak.map({ value > $0.value }) ?? true { peak = (index, value) }
            }
            if let first, let peak, peak.value - first >= peakRise { kept.insert(peak.index) }
        }
        // Counters only grow, so the network totals have no peak to keep.
        if let network = range.first(where: {
            observations[$0].networkRx != nil || observations[$0].networkTx != nil
        }) {
            kept.insert(network)
        }
        return kept.sorted()
    }
}
