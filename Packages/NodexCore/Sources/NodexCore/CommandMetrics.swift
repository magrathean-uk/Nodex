import Foundation

public struct CommandMetricSample: Codable, Equatable, Sendable {
    /// The server the command ran on: one recorder keeps the commands of every server.
    public var serverID: UUID?
    public var label: String
    public var duration: TimeInterval
    public var outputBytes: Int
    public var timedOut: Bool
    public var fallbackUsed: Bool
    public var timestamp: Date

    public init(
        serverID: UUID? = nil,
        label: String,
        duration: TimeInterval,
        outputBytes: Int,
        timedOut: Bool,
        fallbackUsed: Bool,
        timestamp: Date
    ) {
        self.serverID = serverID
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

extension CommandMetricsSummary {
    public init(_ samples: [CommandMetricSample]) {
        self.init(
            totalCommands: samples.count,
            averageDuration: samples.isEmpty ? 0 : samples.map(\.duration).reduce(0, +) / Double(samples.count),
            fallbackCount: samples.filter(\.fallbackUsed).count,
            timeoutCount: samples.filter(\.timedOut).count
        )
    }
}

public enum CommandMetricScope {
    /// The samples of one server, oldest first. A sample without a server is never guessed onto one.
    public static func samples(_ all: [CommandMetricSample], serverID: UUID) -> [CommandMetricSample] {
        all.filter { $0.serverID == serverID }
    }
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
        CommandMetricsSummary(recent)
    }
}
