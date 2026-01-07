import Foundation

enum ByteFormatter {
    static func bytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        guard bytes > 0 else { return "0 B" }
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1024.0 && unitIndex < units.count - 1 {
            value /= 1024.0
            unitIndex += 1
        }
        if value >= 10 || unitIndex == 0 {
            return String(format: "%.0f %@", value, units[unitIndex])
        } else {
            return String(format: "%.1f %@", value, units[unitIndex])
        }
    }

    static func bytesPerSecond(_ value: Int64) -> String {
        let b = bytes(value)
        return "\(b)/s"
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
