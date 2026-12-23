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
}
