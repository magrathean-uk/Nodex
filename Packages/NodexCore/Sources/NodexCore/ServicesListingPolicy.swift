import Foundation

/// What the Services list should show, decided once from loading, search, error and cached state (#49).
public enum ServicesListingPolicy {
    /// Services poll no faster than this, whatever the core readings cadence is.
    public static let minimumListingInterval: TimeInterval = 30

    public static func expectedInterval(serverPollInterval: Int) -> TimeInterval {
        TimeInterval(max(Int(minimumListingInterval), serverPollInterval))
    }

    /// Freshness of the last successful listing, judged against the services cadence.
    public static func freshness(
        lastSuccessAge: TimeInterval?,
        serverPollInterval: Int
    ) -> PollingFreshnessPresentation {
        PollingFreshnessPresentationPolicy.presentation(
            lastUpdatedAge: lastSuccessAge,
            expectedInterval: expectedInterval(serverPollInterval: serverPollInterval)
        )
    }

    public enum Content: Equatable, Sendable {
        /// Connecting, or connected and no listing attempt has finished yet.
        case pendingFirstListing
        /// The listing failed and there is nothing earlier to show.
        case fetchFailed
        /// A listing succeeded and the server has no units.
        case emptyServer
        /// Units exist but the search text matches none of them.
        case noSearchMatches
        /// Units exist but none belongs to the selected filter.
        case emptyFilter
        case rows
    }

    public static func content(
        isConnecting: Bool,
        hasListedSuccessfully: Bool,
        hasFailure: Bool,
        totalCount: Int,
        filteredCount: Int,
        searchIsActive: Bool
    ) -> Content {
        if filteredCount > 0 { return .rows }
        if totalCount == 0 {
            if hasListedSuccessfully { return .emptyServer }
            if hasFailure { return .fetchFailed }
            return .pendingFirstListing
        }
        if isConnecting && !hasListedSuccessfully { return .pendingFirstListing }
        return searchIsActive ? .noSearchMatches : .emptyFilter
    }

    /// The simulated unit state after a demo action, or nil when the action leaves the state alone.
    public static func simulatedActiveState(forAction action: String) -> (active: String, sub: String)? {
        switch action {
        case "start", "restart": return ("active", "running")
        case "stop": return ("inactive", "dead")
        default: return nil
        }
    }

    /// True when the unit detail and the list row describe the same active state. A mismatch
    /// means one of them is waiting for a fresh read and should say so.
    public static func detailAgreesWithRow(rowActiveState: String, rowSubState: String, detailActiveState: String?, detailSubState: String?) -> Bool {
        guard let detailActiveState else { return true }
        let sameActive = rowActiveState.lowercased() == detailActiveState.lowercased()
        guard let detailSubState, !detailSubState.isEmpty else { return sameActive }
        return sameActive && rowSubState.lowercased() == detailSubState.lowercased()
    }
}
