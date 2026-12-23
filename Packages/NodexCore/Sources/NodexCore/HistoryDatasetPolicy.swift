import Foundation

/// One stored sample as History and the CSV export see it. A nil field was not measured.
public struct HistoryObservation: Equatable, Sendable {
    public let timestamp: Date
    public let cpu: Double?
    public let memory: Double?
    public let disk: Double?
    public let temperature: Double?
    public let networkRx: Int64?
    public let networkTx: Int64?

    public init(timestamp: Date, cpu: Double?, memory: Double?, disk: Double?, temperature: Double?,
                networkRx: Int64? = nil, networkTx: Int64? = nil) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.temperature = temperature
        self.networkRx = networkRx
        self.networkTx = networkTx
    }
}

public enum HistoryMetric: CaseIterable, Sendable {
    case cpu, memory, disk, temperature

    public var title: String {
        switch self {
        case .cpu: "CPU Usage"
        case .memory: "Memory Usage"
        case .disk: "Disk Usage"
        case .temperature: "Temperature"
        }
    }

    public var unit: String { self == .temperature ? "°C" : "%" }

    func value(in observation: HistoryObservation) -> Double? {
        switch self {
        case .cpu: observation.cpu
        case .memory: observation.memory
        case .disk: observation.disk
        case .temperature: observation.temperature
        }
    }
}

/// What a prepared dataset was built for. A result is only shown while its server and range still match,
/// and a new revision (a reading, a clear) or expiry tick makes an earlier result out of date.
public struct HistoryDatasetKey: Hashable, Sendable {
    public let serverID: UUID
    public let hours: Int
    public let revision: Int
    public let tick: Int

    public init(serverID: UUID, hours: Int, revision: Int, tick: Int = 0) {
        self.serverID = serverID
        self.hours = hours
        self.revision = revision
        self.tick = tick
    }

    public func isFor(serverID: UUID, hours: Int) -> Bool {
        self.serverID == serverID && self.hours == hours
    }
}

public struct HistorySeriesData: Equatable, Sendable {
    public let metric: HistoryMetric
    /// Reduced to the chart budget; the summary below is computed from every sample.
    public let plot: [ChartPlotPoint]
    public let summary: HistorySeriesSummary?
}

/// Immutable summaries and reduced series for one server, range and revision, built once.
public struct HistoryDataset: Equatable, Sendable {
    public let key: HistoryDatasetKey
    public let count: Int
    public let oldest: Date?
    public let periodStart: Date
    public let periodEnd: Date
    public let series: [HistorySeriesData]

    /// Series with at least one reading; the others reserve no chart.
    public var populated: [HistorySeriesData] { series.filter { !$0.plot.isEmpty } }
    public var hasReadings: Bool { series.contains { !$0.plot.isEmpty } }
}

public enum HistoryDatasetBuilder {
    public static func build(_ observations: [HistoryObservation], key: HistoryDatasetKey, now: Date,
                             budget: Int = ChartSeriesPolicy.defaultBudget) -> HistoryDataset {
        let ordered = HistoryOrdering.isOrdered(observations, by: \.timestamp)
            ? observations : observations.sorted { $0.timestamp < $1.timestamp }
        let series = HistoryMetric.allCases.map { metric -> HistorySeriesData in
            let samples = ordered.compactMap { item in
                metric.value(in: item).map { ChartSample(date: item.timestamp, value: $0) }
            }
            return HistorySeriesData(metric: metric,
                                     plot: ChartSeriesPolicy.plot(samples, budget: budget),
                                     summary: HistorySeriesSummary(
                                        samples,
                                        averaging: HistoryRetentionPolicy.averagingSamples(samples, now: now)))
        }
        return HistoryDataset(
            key: key, count: ordered.count, oldest: ordered.first?.timestamp,
            periodStart: now.addingTimeInterval(-Double(key.hours) * 3600), periodEnd: now, series: series)
    }
}

public enum HistoryOrdering {
    public static func isOrdered<T>(_ items: [T], by date: (T) -> Date) -> Bool {
        var previous: Date?
        for item in items {
            let current = date(item)
            if let previous, current < previous { return false }
            previous = current
        }
        return true
    }

    /// Inserts keeping oldest-first order. An ordinary newest-last append is O(1); an earlier observation is
    /// placed by binary search after any equal timestamps. Returns false when it was out of order.
    @discardableResult
    public static func insert<T>(_ element: T, into items: inout [T], by date: (T) -> Date) -> Bool {
        let when = date(element)
        guard let last = items.last, date(last) > when else {
            items.append(element)
            return true
        }
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if date(items[mid]) <= when { low = mid + 1 } else { high = mid }
        }
        items.insert(element, at: low)
        return false
    }
}

/// CSV text for an export: every observation given, regardless of what a chart displays.
public enum HistoryCSVFormatter {
    public static let header = "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx"

    public static func render(_ observations: [HistoryObservation]) -> String {
        let formatter = ISO8601DateFormatter()
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        var lines = [header]
        lines.reserveCapacity(observations.count + 1)
        for item in observations {
            // A missing reading is a blank cell, never 0.
            lines.append([
                formatter.string(from: item.timestamp), number(item.cpu), number(item.memory),
                number(item.disk), number(item.temperature),
                item.networkRx.map { "\($0)" } ?? "", item.networkTx.map { "\($0)" } ?? "",
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
