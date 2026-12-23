import Foundation

// The formulas behind the CPU and memory figures. Overview and History reach them through the app's `Parsers`,
// Health Rules and the background check through `BackgroundHostFactsPolicy`, so both show the same number. The
// disk figure is the capacity column that `DFLineParser` reads.

/// The time counters of one `cpu` or `cpuN` line of /proc/stat.
public struct CPUTicks: Equatable, Sendable {
    public let total: Double
    /// Idle and iowait: time that is not use.
    public let idle: Double

    /// Only the first eight columns count: guest and guest_nice, the last two, are already part of user and
    /// nice. Nil for any other line and for a counter that is not a plain number.
    public static func parse(_ line: Substring) -> (label: String, ticks: CPUTicks)? {
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        guard let label = parts.first, label.hasPrefix("cpu") else { return nil }
        let columns = parts.dropFirst().prefix(8)
        let values = columns.compactMap { UInt64($0) }.map { Double($0) }
        guard values.count == columns.count, values.count >= 5 else { return nil }
        return (String(label), CPUTicks(total: values.reduce(0, +), idle: values[3] + values[4]))
    }

    /// Use in percent since an earlier sample. Nil when the counters did not advance (a restart sets them back):
    /// that is no reading, not an idle CPU.
    public func usagePercent(since earlier: CPUTicks) -> Double? {
        let elapsed = total - earlier.total
        guard elapsed > 0 else { return nil }
        return min(max((elapsed - (idle - earlier.idle)) / elapsed * 100, 0), 100)
    }
}

/// The fields of /proc/meminfo the app uses, in bytes.
public struct MemInfo: Equatable, Sendable {
    public let totalBytes: Int64
    public let freeBytes: Int64
    /// The kernel's own estimate, or free plus buffers plus cache where it reports none.
    public let availableBytes: Int64
    public let buffersBytes: Int64
    public let cachedBytes: Int64
    public let swapTotalBytes: Int64
    public let swapFreeBytes: Int64

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    public var usedPercent: Double? { MetricReadingPolicy.percent(used: usedBytes, total: totalBytes) }

    private static let usedKeys: Set<String> = [
        "MemTotal", "MemFree", "MemAvailable", "Buffers", "Cached", "SReclaimable", "SwapTotal", "SwapFree",
    ]

    /// Nil when the total is missing, or when nothing says how much of it is available.
    public static func parse(_ raw: String) -> MemInfo? {
        // A quarter of the range each, so that no sum of these fields can overflow, here or in a view.
        let largest = Int64.max / 4
        var map: [String: Int64] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: ":")
            guard parts.count >= 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            guard usedKeys.contains(key),
                let text = parts[1].split(whereSeparator: { $0.isWhitespace }).first,
                let value = Int64(text), value >= 0
            else { continue }
            map[key] = min(SaturatingArithmetic.multiply(value, 1024), largest)
        }

        guard let total = map["MemTotal"], total > 0 else { return nil }
        let buffers = map["Buffers"] ?? 0
        let cached = (map["Cached"] ?? 0) + (map["SReclaimable"] ?? 0)
        guard let available = map["MemAvailable"] ?? map["MemFree"].map({ $0 + buffers + cached }) else { return nil }
        return MemInfo(
            totalBytes: total, freeBytes: map["MemFree"] ?? 0, availableBytes: available,
            buffersBytes: buffers, cachedBytes: cached,
            swapTotalBytes: map["SwapTotal"] ?? 0, swapFreeBytes: map["SwapFree"] ?? 0)
    }
}
