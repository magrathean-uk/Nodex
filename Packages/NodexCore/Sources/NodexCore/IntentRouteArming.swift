import Foundation

/// Issue #26 item 33: a Shortcut or intent route to a container or service is armed only once the switch to the
/// route's server has happened, and only for the server then selected. A route tagged for another server is
/// never acted on, so a same-named container or service on the previous server cannot be reached.
public enum IntentRouteArming {
    /// The server to tag a container or service route with, or nil when nothing may be armed: no server is
    /// selected, or the route names a server other than the selected one (the switch did not happen).
    public static func armedServerID(requested: UUID?, selected: UUID?) -> UUID? {
        guard let selected, requested == nil || requested == selected else { return nil }
        return selected
    }

    /// Whether a pending route may be acted on: it was armed for the server that is selected now.
    public static func isCurrent(routeServerID: UUID, selected: UUID?) -> Bool { routeServerID == selected }
}

/// Issue #35: what a queued route may do once the switch to its server has been attempted.
public enum IntentRouteOutcome: Equatable, Sendable {
    /// The route may be armed, tagged for this server.
    case armed(UUID)
    /// The named server no longer exists. Nothing runs, and nothing falls back to the selected server.
    case serverUnavailable
    /// The named server exists but is not the selected one (the switch did not happen). Nothing runs.
    case notSwitched

    public static func resolve(requested: UUID?, selected: UUID?, available: Set<UUID>) -> IntentRouteOutcome {
        if let requested, !available.contains(requested) { return .serverUnavailable }
        guard let armed = IntentRouteArming.armedServerID(requested: requested, selected: selected) else {
            return .notSwitched
        }
        return .armed(armed)
    }

    /// A short explanation for the user when the route could not run, or nil when it was armed.
    public var userMessage: String? {
        switch self {
        case .armed: return nil
        case .serverUnavailable: return "That server is no longer in Nodex, so the shortcut did not run."
        case .notSwitched: return "Nodex could not switch to that server, so the shortcut did not run."
        }
    }
}

/// Whether the service or container that a Shortcut names can be opened on its server. Only a listed one is armed:
/// a route left waiting for a list would open, and ask to run its action, at some later and unrelated moment.
public enum IntentRouteTarget: Equatable, Sendable {
    case ready
    /// Connected, but no list has been read yet, so nothing is known about the target.
    case waiting
    case notConnected
    /// The list could not be read. That does not mean the target is gone.
    case unreadable
    /// The list was read and the target is not in it.
    case notListed

    public static func resolve(
        isConnected: Bool, isListed: Bool, hasListing: Bool, listingFailed: Bool
    ) -> IntentRouteTarget {
        guard isConnected else { return .notConnected }
        if isListed { return .ready }
        if listingFailed { return .unreadable }
        return hasListing ? .notListed : .waiting
    }

    /// Why the target was not opened, or nil when it is.
    public func userMessage(item: String, server: String) -> String? {
        switch self {
        case .ready:
            return nil
        case .notConnected:
            return "Nodex is not connected to \(server), so it did not open \(item)."
        case .waiting, .unreadable:
            return "Nodex could not read the list on \(server), so it did not open \(item)."
        case .notListed:
            return "\(item) is not in the list on \(server). It may have been removed or renamed."
        }
    }
}

/// Issue #35: what opening a background-alert notification should tell the user.
public enum AlertOpenOutcome: Equatable, Sendable {
    case finding(serverName: String, title: String)
    case noLongerFiring(serverName: String)
    case serverUnavailable

    /// - Parameters:
    ///   - serverName: the name of the notification's server, nil when that server was deleted.
    ///   - firingTitle: the title of the finding if it is still firing on that server.
    public static func resolve(serverName: String?, firingTitle: String?) -> AlertOpenOutcome {
        guard let serverName else { return .serverUnavailable }
        guard let firingTitle else { return .noLongerFiring(serverName: serverName) }
        return .finding(serverName: serverName, title: firingTitle)
    }

    public var title: String {
        switch self {
        case .finding(let name, _): return name
        case .noLongerFiring(let name): return name
        case .serverUnavailable: return "Server not available"
        }
    }

    public var message: String {
        switch self {
        case .finding(_, let title): return "Active alert: \(title)"
        case .noLongerFiring: return "This alert is no longer active. It may have recovered or been acknowledged."
        case .serverUnavailable: return "The server for this alert is no longer in Nodex."
        }
    }
}
