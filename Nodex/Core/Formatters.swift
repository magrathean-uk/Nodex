import Foundation
import NodexCore

enum ByteFormatter {
    static func bytes(_ bytes: Int64) -> String {
        MetricFormatPolicy.capacity(bytes)
    }

    static func bytesPerSecond(_ value: Int64) -> String {
        MetricFormatPolicy.rate(bytesPerSecond: Double(value))
    }

    /// Rates keep their fractional part; list and detail both use this.
    static func bytesPerSecond(_ value: Double) -> String {
        MetricFormatPolicy.rate(bytesPerSecond: value)
    }

    static func bitRate(_ bytesPerSec: Double) -> String {
        let bits = bytesPerSec * 8
        if bits >= 1_000_000_000 {
            return String(format: "%.1f Gbps", bits / 1_000_000_000)
        } else if bits >= 1_000_000 {
            return String(format: "%.1f Mbps", bits / 1_000_000)
        } else if bits >= 1_000 {
            return String(format: "%.0f Kbps", bits / 1_000)
        } else {
            return String(format: "%.0f bps", bits)
        }
    }
}
