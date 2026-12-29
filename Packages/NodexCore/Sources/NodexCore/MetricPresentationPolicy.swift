import Foundation

/// How serious a reading is. Ordinary values are `.normal`; only a crossed boundary is a condition.
public enum MetricSeverity: Int, Comparable, Equatable, Sendable {
    case normal
    case warning
    case critical

    public static func < (lhs: MetricSeverity, rhs: MetricSeverity) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One place that turns a reading into a condition, so Overview, fleet, detail and History agree at each boundary.
/// A boundary value belongs to the higher severity (80 is a warning, 90 is critical).
public enum MetricSeverityPolicy {
    public static let percentWarning = FleetSummaryPolicy.warningPercent
    public static let percentCritical = FleetSummaryPolicy.criticalPercent
    public static let temperatureWarning = 70.0
    public static let temperatureCritical = 85.0

    public static func percent(_ value: Double?) -> MetricSeverity {
        severity(value, warning: percentWarning, critical: percentCritical)
    }

    public static func temperature(_ celsius: Double?) -> MetricSeverity {
        severity(celsius, warning: temperatureWarning, critical: temperatureCritical)
    }

    /// For a rule the user has enabled: its own threshold is the warning boundary.
    public static func percent(_ value: Double?, enabledRuleThreshold: Double?) -> MetricSeverity {
        guard let threshold = enabledRuleThreshold, threshold.isFinite else { return percent(value) }
        return severity(value, warning: threshold, critical: max(threshold, percentCritical))
    }

    private static func severity(_ value: Double?, warning: Double, critical: Double) -> MetricSeverity {
        guard let value, value.isFinite else { return .normal }
        if value >= critical { return .critical }
        if value >= warning { return .warning }
        return .normal
    }
}

/// One formatting policy for capacities, rates and percentages.
public enum MetricFormatPolicy {
    private static let binaryUnits = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]

    /// Binary capacity: 1.5 GiB, 12 GiB. One decimal below 10, none above.
    public static func capacity(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return scaled(Double(bytes), suffix: "")
    }

    /// Bytes received and sent since a counter began, in capacity units: "1.5 KiB / 648 B". A direction that was not
    /// read says so and never reads as 0. Nil when neither was read.
    public static func transferTotals(received: Int64?, sent: Int64?) -> String? {
        guard received != nil || sent != nil else { return nil }
        return [received, sent].map { $0.map(capacity) ?? "Unavailable" }.joined(separator: " / ")
    }

    /// Bytes per second with the same units as capacity. Small fractions survive: 0.5 B/s, 1.5 KiB/s.
    public static func rate(bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 B/s" }
        return scaled(bytesPerSecond, suffix: "/s")
    }

    /// The link speed that sysfs reports, in megabits per second: 100 Mbps, 1 Gbps, 2.5 Gbps. Every digit stays, so an
    /// adapter is never shown slower than it is. Nil when there is no usable speed: none read, no number, 0 or the -1
    /// of a link that does not know its speed.
    public static func linkSpeed(megabits reported: String?) -> String? {
        guard let reported, let megabits = Int(reported), megabits > 0 else { return nil }
        guard megabits >= 1_000 else { return "\(megabits) Mbps" }
        var gigabits = "\(megabits / 1_000)"
        if megabits % 1_000 > 0 {
            gigabits += String(format: ".%03d", megabits % 1_000)
            while gigabits.hasSuffix("0") { gigabits.removeLast() }
        }
        return "\(gigabits) Gbps"
    }

    /// How long the server has been up, in its two largest units: "3 days, 5 hours". Nil when the server reported
    /// none, which reads as 0.
    public static func uptime(seconds: Int64) -> String? {
        guard seconds > 0 else { return nil }
        func text(_ count: Int64, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s")" }
        let minutes = seconds / 60 % 60
        let hours = seconds / 3_600 % 24
        let days = seconds / 86_400
        if days > 0 { return hours > 0 ? "\(text(days, "day")), \(text(hours, "hour"))" : text(days, "day") }
        if hours > 0 { return minutes > 0 ? "\(text(hours, "hour")), \(text(minutes, "minute"))" : text(hours, "hour") }
        return minutes > 0 ? text(minutes, "minute") : "Under a minute"
    }

    /// Compact places (rows, chips) show whole numbers.
    public static func compactPercent(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        // A server can report a used size far above the total; Int() traps on what does not fit.
        return "\(Int(min(max(value.rounded(), -999_999), 999_999)))%"
    }

    private static func scaled(_ raw: Double, suffix: String) -> String {
        var value = raw
        var index = 0
        while value >= 1024 && index < binaryUnits.count - 1 {
            value /= 1024
            index += 1
        }
        // A value that would round up to 1024 moves to the next unit.
        if value.rounded() >= 1024 && index < binaryUnits.count - 1 {
            value /= 1024
            index += 1
        }
        let decimals = value >= 10 || (index == 0 && suffix.isEmpty) ? 0 : 1
        return String(format: "%.\(decimals)f %@%@", value, binaryUnits[index], suffix)
    }
}

/// Splits one `df -P` line into its fields. The mount point is the rest of the line, so it may contain spaces.
public enum DFLineParser {
    public struct Fields: Equatable, Sendable {
        public var device: String
        public var fsType: String
        public var totalBytes: Int64
        public var usedBytes: Int64
        /// df's own capacity figure, which leaves out the blocks reserved for the system: it says when ordinary
        /// users run out of space, and the rules judge it. Nil when df prints none.
        public var usedPercent: Int?
        public var mountPoint: String
    }

    /// `hasType` is false for output of df without `-T`; the type is then empty.
    public static func parse(_ line: String, hasType: Bool = true) -> Fields? {
        var rest = Substring(line)
        var head: [Substring] = []
        let sizes = hasType ? 2 : 1
        while head.count < sizes + 4 {
            rest = rest.drop(while: { $0.isWhitespace })
            guard let end = rest.firstIndex(where: { $0.isWhitespace }) else { return nil }
            head.append(rest[rest.startIndex..<end])
            rest = rest[end...]
        }
        let mount = rest.drop(while: { $0.isWhitespace })
        guard !mount.isEmpty else { return nil }
        let mountPoint = String(mount).trimmingCharacters(in: .whitespacesAndNewlines)
        let total = Int64(head[sizes]) ?? 0
        let used = Int64(head[sizes + 1]) ?? 0
        guard total >= 0, used >= 0 else { return nil }
        return Fields(
            device: String(head[0]), fsType: hasType ? String(head[1]) : "",
            totalBytes: total, usedBytes: used,
            usedPercent: percentValue(String(head[sizes + 3])).map { min(max($0, 0), 100) },
            mountPoint: mountPoint)
    }
}
