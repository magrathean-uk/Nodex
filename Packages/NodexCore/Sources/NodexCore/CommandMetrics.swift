import Foundation

public struct CommandMetricSample: Codable, Equatable, Sendable {
    public var label: String
    public var duration: TimeInterval
    public var outputBytes: Int
    public var timedOut: Bool
    public var fallbackUsed: Bool
    public var timestamp: Date

    public init(
        label: String,
        duration: TimeInterval,
        outputBytes: Int,
        timedOut: Bool,
        fallbackUsed: Bool,
        timestamp: Date
    ) {
        self.label = label
        self.duration = duration
        self.outputBytes = outputBytes
        self.timedOut = timedOut
        self.fallbackUsed = fallbackUsed
        self.timestamp = timestamp
    }
}

public struct CommandMetricsSummary: Equatable, Sendable {
    public var totalCommands: Int
    public var averageDuration: TimeInterval
    public var fallbackCount: Int
    public var timeoutCount: Int
}

public struct CommandMetricsRecorder: Sendable {
    public private(set) var recent: [CommandMetricSample] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 200) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func record(_ sample: CommandMetricSample) {
        recent.append(sample)
        if recent.count > maxEntries {
            recent.removeFirst(recent.count - maxEntries)
        }
    }

    public var summary: CommandMetricsSummary {
        guard !recent.isEmpty else {
            return CommandMetricsSummary(totalCommands: 0, averageDuration: 0, fallbackCount: 0, timeoutCount: 0)
        }
        return CommandMetricsSummary(
            totalCommands: recent.count,
            averageDuration: recent.map(\.duration).reduce(0, +) / Double(recent.count),
            fallbackCount: recent.filter(\.fallbackUsed).count,
            timeoutCount: recent.filter(\.timedOut).count
        )
    }
}
