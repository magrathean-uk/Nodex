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
