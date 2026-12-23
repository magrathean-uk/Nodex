import Foundation

/// How a lost connection is tried again, and what the screens say meanwhile.
public enum ReconnectPolicy {
    /// After this many attempts in a row the waits become long; they never end while the app is open.
    public static let quickAttempts = 10
    public static let longWait: TimeInterval = 300

    /// The wait before an attempt, counted from 1: 2, 4, 8, 16, 32, then 60 seconds, then `longWait`.
    public static func delay(beforeAttempt attempt: Int) -> TimeInterval {
        if waitsLong(beforeAttempt: attempt) { return longWait }
        return min(pow(2, Double(max(1, attempt))), 60)
    }

    public static func waitsLong(beforeAttempt attempt: Int) -> Bool { attempt > quickAttempts }

    /// Keeps the cause on screen: a mistyped host name must not read as a connection that was lost.
    /// `reason` is the text of the last failure. While Nodex retries, its advice to tap is left out.
    public static func message(hasConnected: Bool, reason: String, waitsLong: Bool) -> String {
        let cause = reason.replacingOccurrences(of: "Tap to reconnect.", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [hasConnected ? "Connection lost." : "Could not connect."]
        if !cause.isEmpty { parts.append(cause) }
        if waitsLong { parts.append("Nodex tries again every 5 minutes.") }
        return parts.joined(separator: " ")
    }
}

/// Finds the moment at which waiting for a retry is pointless, because the device got a network back.
public struct NetworkReturnDetector: Sendable {
    private var hasSeenPath = false
    /// A network came back and nobody has acted on it yet.
    public private(set) var hasNews = false

    public init() {}

    /// Call for each report of the system's path monitor. The first one only describes the network as it is, so
    /// a usable one there is no news; any later usable path (Wi-Fi again, a VPN that came up) is.
    public mutating func observe(isUsable: Bool) {
        if hasSeenPath { hasNews = isUsable }
        hasSeenPath = true
    }

    /// Reports the news once.
    public mutating func takeNews() -> Bool {
        defer { hasNews = false }
        return hasNews
    }
}

/// Whether the counters of an earlier poll still tell something about the load now.
public enum RateBaselinePolicy {
    /// The seconds between the two readings, or nil when the earlier one is missing or too old: the difference
    /// would then be an average over the absence and not a current load.
    public static func interval(
        since previous: Date?, to now: Date, pollInterval: TimeInterval
    ) -> TimeInterval? {
        guard let previous else { return nil }
        let elapsed = now.timeIntervalSince(previous)
        guard elapsed > 0, elapsed <= max(60, pollInterval * 3) else { return nil }
        return elapsed
    }
}
