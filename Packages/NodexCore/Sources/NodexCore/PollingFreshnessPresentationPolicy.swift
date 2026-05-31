import Foundation

public struct PollingFreshnessPresentation: Equatable, Sendable {
    public let state: PollingFreshnessState
    public let title: String
    public let detail: String

    public init(state: PollingFreshnessState, title: String, detail: String) {
        self.state = state
        self.title = title
        self.detail = detail
    }
}

public enum PollingFreshnessPresentationPolicy {
    public static func presentation(
        lastUpdatedAge: TimeInterval?,
        expectedInterval: TimeInterval
    ) -> PollingFreshnessPresentation {
        let state = PollingLifecyclePolicy.freshnessState(
            lastUpdatedAge: lastUpdatedAge,
            expectedInterval: expectedInterval
        )
        let detail = detailText(for: state, lastUpdatedAge: lastUpdatedAge)

        switch state {
        case .unavailable:
            return PollingFreshnessPresentation(
                state: .unavailable,
                title: "Waiting",
                detail: detail
            )
        case .live:
            return PollingFreshnessPresentation(
                state: .live,
                title: "Live",
                detail: detail
            )
        case .delayed:
            return PollingFreshnessPresentation(
                state: .delayed,
                title: "Delayed",
                detail: detail
            )
        case .stale:
            return PollingFreshnessPresentation(
                state: .stale,
                title: "Stale",
                detail: detail
            )
        }
    }

    public static func ageDescription(lastUpdatedAge: TimeInterval?) -> String {
        guard let lastUpdatedAge else { return "never" }

        let age = max(0, lastUpdatedAge)
        if age < 1 {
            return "just now"
        }
        if age < 60 {
            return "\(Int(age.rounded(.down)))s ago"
        }

        let minutes = Int((age / 60).rounded(.down))
        if minutes < 60 {
            return "\(minutes)m ago"
        }

        let hours = Int((age / 3_600).rounded(.down))
        if hours < 24 {
            return "\(hours)h ago"
        }

        let days = Int((age / 86_400).rounded(.down))
        return "\(days)d ago"
    }

    private static func detailText(
        for state: PollingFreshnessState,
        lastUpdatedAge: TimeInterval?
    ) -> String {
        switch state {
        case .unavailable:
            return "No successful refresh yet."
        case .live, .delayed, .stale:
            return "Updated \(ageDescription(lastUpdatedAge: lastUpdatedAge))"
        }
    }
}
