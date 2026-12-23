import Foundation

/// One definition of memory use for Overview, detail, history and rule facts.
///
/// Used memory is the physical total minus the kernel's available estimate (`MemAvailable`, or free plus
/// buffers plus cache when the host does not report it), clamped to 0...total. The ring shows only the
/// mutually exclusive `used` and `available` parts, so they always sum to the total. Reported free, buffers
/// and cache are overlapping detail lines and never ring sectors.
public struct MemoryBreakdown: Equatable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let availableBytes: Int64
    public let freeBytes: Int64
    public let buffersBytes: Int64
    public let cachedBytes: Int64

    /// Nil when the physical total is unknown (zero or negative): there is nothing to reconcile against.
    public init?(total: Int64, available: Int64?, free: Int64, buffers: Int64, cached: Int64) {
        guard total > 0 else { return nil }
        let free = max(0, free)
        let buffers = max(0, buffers)
        let cached = max(0, cached)
        let rawAvailable = available ?? (free + buffers + cached)
        let clampedAvailable = min(max(0, rawAvailable), total)
        self.totalBytes = total
        self.availableBytes = clampedAvailable
        self.usedBytes = total - clampedAvailable
        self.freeBytes = min(free, total)
        self.buffersBytes = min(buffers, total)
        self.cachedBytes = min(cached, total)
    }

    public var usedPercent: Double { Double(usedBytes) / Double(totalBytes) * 100 }

    /// Cache and buffers together, as one detail line.
    public var cacheAndBuffersBytes: Int64 { min(buffersBytes + cachedBytes, totalBytes) }

    /// Ring sectors: used and available, summing exactly to the total.
    public var ringBytes: [(label: String, bytes: Int64)] {
        [("Used", usedBytes), ("Available", availableBytes)]
    }
}

/// Orders publications for one server by observation time, so a delayed startup result cannot replace newer data.
/// A published time that is still to come was noted before the clock was set back. It orders nothing any more, or
/// every reading would be dropped until the clock has caught up.
public enum PublicationOrder {
    public static func mayPublish(observedAt: Date, newestPublished: Date?, now: Date = Date()) -> Bool {
        guard let newestPublished, newestPublished <= now else { return true }
        return observedAt > newestPublished
    }
}
