import Foundation

/// How a reading compares with the recorded history of the same metric.
public enum AnomalyResult: Equatable, Sendable {
    case normal
    case anomaly(LinuxMonitorFinding)
    /// Nothing was compared: only `samples` usable readings are stored.
    case notEnoughHistory(samples: Int)
}

/// One metric of the report. `current` is nil when the server has given no live reading of it yet.
public struct AnomalyMetric: Equatable, Sendable {
    public var name: String
    public var samples: [Double]
    public var current: Double?

    public init(name: String, samples: [Double], current: Double?) {
        self.name = name
        self.samples = samples
        self.current = current
    }
}

public enum AnomalyBaselinePolicy {
    public static let minimumSamples = 8

    /// The anomalies, and a note for every metric that was not compared. Empty only when all are normal.
    public static func findings(for metrics: [AnomalyMetric]) -> [LinuxMonitorFinding] {
        metrics.compactMap { metric in
            guard let current = metric.current, current.isFinite else {
                return notChecked(title(metric.name), "there is no live reading yet.")
            }
            switch evaluate(metric: metric.name, samples: metric.samples, current: current) {
            case .normal:
                return nil
            case .anomaly(let finding):
                return finding
            case .notEnoughHistory(let samples):
                return notChecked(
                    title(metric.name), "not enough history (\(samples) of \(minimumSamples) readings needed).")
            }
        }
    }

    /// `samples` and `current` are percentages.
    public static func evaluate(metric: String, samples: [Double], current: Double) -> AnomalyResult {
        let clean = samples.filter(\.isFinite)
        guard clean.count >= minimumSamples else { return .notEnoughHistory(samples: clean.count) }
        guard current.isFinite else { return .normal }
        let mean = clean.reduce(0, +) / Double(clean.count)
        let variance = clean.map { pow($0 - mean, 2) }.reduce(0, +) / Double(clean.count)
        let stddev = max(sqrt(variance), 0.1)
        let delta = abs(current - mean)
        var threshold = max(10, abs(mean) * 0.25)
        if current > mean {
            // A value that is normally high has little room to rise, so half of that room is already a change.
            threshold = min(threshold, max(5, (100 - mean) / 2))
        }
        guard delta >= threshold else { return .normal }
        let z = delta / stddev
        guard z >= 4 else { return .normal }
        let label = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        return .anomaly(
            LinuxMonitorFinding(
                title: "\(title(metric)) anomaly",
                message: "\(label.isEmpty ? "Metric" : label) is \(formatMonitorNumber(current)); normal is \(formatMonitorNumber(mean)).",
                severity: z >= 6 ? .critical : .warning
            ))
    }

    private static func title(_ metric: String) -> String {
        let label = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return "Metric" }
        return label.count <= 3 ? label.uppercased() : label.capitalized
    }
}
