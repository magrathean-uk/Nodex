import Foundation

public struct NetworkStreamFrameParser: Sendable {
    private let marker: Data
    private let maxBufferedBytes: Int
    private var buffer = Data()
    public private(set) var wasTrimmed = false

    public init(marker: String, maxBufferedBytes: Int) {
        self.marker = Data(marker.utf8)
        self.maxBufferedBytes = max(1, maxBufferedBytes)
    }

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)
        var frames: [String] = []
        while let range = buffer.range(of: marker) {
            let frame = buffer[..<range.lowerBound]
            frames.append(String(decoding: frame, as: UTF8.self))
            buffer.removeSubrange(..<range.upperBound)
        }
        if buffer.count > maxBufferedBytes {
            buffer = buffer.suffix(maxBufferedBytes)
            wasTrimmed = true
        }
        return frames
    }

    public mutating func appendString(_ string: String) -> [String] {
        append(Data(string.utf8))
    }
}

/// Turns the frames of the live network stream into rates. Each frame starts with the host's uptime, so frames
/// that a slow link held back and delivered together are still divided by the time that passed between them on
/// the host.
public struct NetworkStreamRateMeter: Sendable {
    public static let marker = "__NDX_END__"

    /// One frame about every half second. Some small systems have a `sleep` that takes whole seconds only;
    /// without any pause the loop ends, so it never runs flat out on the host.
    public static let command =
        "while true; do cat /proc/uptime /proc/net/dev; printf '\\n\(marker)\\n'; "
        + "sleep 0.5 2>/dev/null || sleep 1 || exit 1; done"

    /// Frames are sent at least 0.5 s apart. A shorter interval was measured by arrival and says nothing about
    /// the traffic, so it gives no rate.
    public static let minimumInterval: TimeInterval = 0.25

    private struct Sample {
        let rx: Int64
        let tx: Int64
        let uptime: TimeInterval?
        let receivedAt: Date
    }

    /// The interfaces of the frame before.
    private var previous: [String: Sample] = [:]

    public init() {}

    /// The bytes per second of every interface that the frame before had too; empty for a first frame, and nil
    /// for a frame without a single readable interface, which is not a reading.
    public mutating func rates(from frame: String, receivedAt: Date) -> [String: (rx: Int64, tx: Int64)]? {
        var uptime: TimeInterval?
        var current: [String: Sample] = [:]
        var rates: [String: (rx: Int64, tx: Int64)] = [:]
        for line in frame.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else {
                if uptime == nil, current.isEmpty { uptime = Self.uptime(in: line) }
                continue
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let counters = line[line.index(after: colon)...].split(whereSeparator: \.isWhitespace)
            // Never negative: the difference of two such counters cannot overflow.
            guard counters.count >= 9, let rx = Int64(counters[0]), let tx = Int64(counters[8]), rx >= 0, tx >= 0
            else { continue }
            let sample = Sample(rx: rx, tx: tx, uptime: uptime, receivedAt: receivedAt)
            current[name] = sample
            guard let before = previous[name] else { continue }
            let seconds = Self.seconds(from: before, to: sample)
            // Counters that went back were reset; the next frame has a baseline again.
            guard seconds >= Self.minimumInterval, rx >= before.rx, tx >= before.tx else { continue }
            rates[name] = (
                rx: Self.bytesPerSecond(rx - before.rx, over: seconds),
                tx: Self.bytesPerSecond(tx - before.tx, over: seconds)
            )
        }
        guard !current.isEmpty else { return nil }
        previous = current
        return rates
    }

    private static func uptime(in line: Substring) -> TimeInterval? {
        guard let first = line.split(whereSeparator: \.isWhitespace).first, let value = Double(first),
            (0...3_200_000_000).contains(value)
        else { return nil }
        return value
    }

    /// By the host's clock, or by arrival when the host does not report its uptime.
    private static func seconds(from before: Sample, to now: Sample) -> TimeInterval {
        if let start = before.uptime, let end = now.uptime { return end - start }
        return now.receivedAt.timeIntervalSince(before.receivedAt)
    }

    /// Clamped: counters come from the server, and a rate above Int64.max would trap on conversion.
    private static func bytesPerSecond(_ bytes: Int64, over seconds: TimeInterval) -> Int64 {
        let rate = Double(bytes) / seconds
        return rate < 9.2e18 ? Int64(rate) : Int64.max
    }
}
