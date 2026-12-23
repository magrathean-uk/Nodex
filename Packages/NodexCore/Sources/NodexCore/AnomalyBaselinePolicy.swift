import Foundation

public enum AnomalyBaselinePolicy {
    public static func evaluate(metric: String, samples: [Double], current: Double) -> LinuxMonitorFinding? {
        let clean = samples.filter(\.isFinite)
        guard clean.count >= 8, current.isFinite else { return nil }
        let mean = clean.reduce(0, +) / Double(clean.count)
        let variance = clean.map { pow($0 - mean, 2) }.reduce(0, +) / Double(clean.count)
        let stddev = max(sqrt(variance), 0.1)
        let delta = abs(current - mean)
        guard delta >= max(10, abs(mean) * 0.25) else { return nil }
        let z = delta / stddev
        guard z >= 4 else { return nil }
        let label = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = "\(label.isEmpty ? "Metric" : label.uppercased()) anomaly"
        return LinuxMonitorFinding(
            title: title,
            message: "\(label.isEmpty ? "Metric" : label) is \(formatMonitorNumber(current)); normal is \(formatMonitorNumber(mean)).",
            severity: z >= 6 ? .critical : .warning
        )
    }
}
