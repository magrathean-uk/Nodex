public enum PollingFreshnessState: Equatable, Sendable {
    case unavailable
    case live
    case delayed
    case stale
}

public enum PollingLifecyclePolicy {
    public static func freshnessState(lastUpdatedAge: Double?, expectedInterval: Double) -> PollingFreshnessState {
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
