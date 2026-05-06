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
        guard let lastPersistedAt else { return true }
        let age = now.timeIntervalSince(lastPersistedAt)
        guard age >= minimumInterval else { return false }
        guard let previous else { return true }
        if age >= forceInterval { return true }
        return abs(current.cpuUsage - previous.cpuUsage) >= percentDelta
            || abs(current.memoryUsage - previous.memoryUsage) >= percentDelta
            || abs(current.diskUsage - previous.diskUsage) >= percentDelta
    }
}

public enum HistoryDecimationPolicy {
    public static func bucketSize(forAge age: TimeInterval) -> TimeInterval {
        switch age {
        case ..<3_600: return 10
        case ..<86_400: return 60
        case ..<604_800: return 300
        default: return 900
        }
    }

    public static func bucketStart(for date: Date, now: Date) -> Date {
        let age = max(0, now.timeIntervalSince(date))
        let bucket = bucketSize(forAge: age)
        let t = floor(date.timeIntervalSince1970 / bucket) * bucket
        return Date(timeIntervalSince1970: t)
    }
}
