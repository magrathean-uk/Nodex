import Foundation

/// Issue #37: an open container detail, and any confirmation raised from it, belongs to one server and one
/// container. When either stops being the live selection the detail is invalid and nothing may run from it.
public enum ContainerDetailBinding: Equatable, Sendable {
    /// The container is listed on the server the detail was opened for.
    case live
    /// The selected server is no longer the one the detail was opened for.
    case serverChanged
    /// The server is unchanged but the container has left its list (removed or renamed away).
    case gone

    public static func resolve(boundServerID: UUID, selectedServerID: UUID?, containerListed: Bool) -> ContainerDetailBinding {
        guard boundServerID == selectedServerID else { return .serverChanged }
        return containerListed ? .live : .gone
    }

    /// Whether a pending confirmation may still run.
    public var allowsAction: Bool { self == .live }

    public var invalidationMessage: String? {
        switch self {
        case .live: return nil
        case .serverChanged: return "The selected server changed, so this container action was cancelled."
        case .gone: return "This container is no longer listed, so the action was cancelled."
        }
    }
}

/// Issue #37: whether the refreshed list already shows the result of a confirmed action.
public enum ContainerActionVerification {
    /// The running state a successful action should lead to, or nil for removal (the container should disappear).
    public static func expectedRunning(after action: DockerCommandAction) -> Bool? {
        switch action {
        case .start, .restart: return true
        case .stop: return false
        case .removeForce: return nil
        }
    }

    /// True when the refreshed list still shows the old state, so the detail should say the change is awaiting
    /// verification rather than present the old state as current.
    public static func isPendingVerification(after action: DockerCommandAction, listedRunning: Bool) -> Bool {
        guard let expected = expectedRunning(after: action) else { return false }
        return listedRunning != expected
    }
}
