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

    public static func freshnessWindow(forPollInterval pollInterval: TimeInterval) -> TimeInterval {
        max(30, max(0, pollInterval) * 3)
    }

    public static func appFreshnessState(
        lastUpdated: Date?,
        now: Date,
        pollInterval: TimeInterval
    ) -> PollingFreshnessState {
        guard let lastUpdated else { return .unavailable }
        let age = max(0, now.timeIntervalSince(lastUpdated))
        return age >= freshnessWindow(forPollInterval: pollInterval) ? .stale : .live
    }

    public static func freshnessState(
        lastUpdatedAge: Double?,
        expectedInterval: Double
    ) -> PollingFreshnessState {
        guard let lastUpdatedAge else { return .unavailable }
        let clampedInterval = max(1, expectedInterval)
        let age = max(0, lastUpdatedAge)

        if age <= clampedInterval * 1.5 {
            return .live
        }
        if age <= clampedInterval * 3 {
            return .delayed
        }
        return .stale
    }
}
