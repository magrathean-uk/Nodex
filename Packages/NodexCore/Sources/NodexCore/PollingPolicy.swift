import Foundation

public enum PollingFreshnessState: Equatable, Sendable {
    case unavailable
    case live
    case delayed
    case stale
}

public enum PollingLifecyclePolicy {
    public static func jitteredInterval(
        base: TimeInterval,
        jitterFraction: TimeInterval = 0.2
    ) -> TimeInterval {
        jitteredInterval(
            base: base,
            jitterFraction: jitterFraction,
            randomFactor: Double.random(in: -1...1)
        )
    }

    public static func jitteredInterval(
        base: TimeInterval,
        jitterFraction: TimeInterval = 0.2,
        randomFactor: TimeInterval
    ) -> TimeInterval {
        let clampedBase = max(0, base)
        let clampedJitter = max(0, min(jitterFraction, 1))
        let clampedRandom = max(-1, min(randomFactor, 1))
        return clampedBase + (clampedBase * clampedJitter * clampedRandom)
    }

    /// The ages up to which a reading counts as live, and after that as delayed. When the next reading arrives, the
    /// one before is as old as a jittered wait and two reads. At a short interval the reads weigh most, so a reading
    /// is live for at least five seconds beyond the interval.
    public static func freshnessLimits(expectedInterval: TimeInterval) -> (live: TimeInterval, delayed: TimeInterval) {
        let interval = max(1, expectedInterval)
        let live = max(interval * 1.5, interval + 5)
        return (live, live * 2)
    }

    public static func freshnessState(
        lastUpdatedAge: Double?,
        expectedInterval: Double
    ) -> PollingFreshnessState {
        guard let lastUpdatedAge else { return .unavailable }
        let limits = freshnessLimits(expectedInterval: expectedInterval)
        let age = max(0, lastUpdatedAge)

        if age <= limits.live {
            return .live
        }
        if age <= limits.delayed {
            return .delayed
        }
        return .stale
    }
}
