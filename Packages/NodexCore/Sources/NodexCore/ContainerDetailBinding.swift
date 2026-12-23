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
public enum ContainerActionVerification: Equatable, Sendable {
    /// The list shows the state the action leads to.
    case confirmed
    /// The list was read before the action ended, so it cannot show the result yet.
    case waiting
    /// The list was read after the action and shows another state, such as a container that exited at once.
    case differs

    /// The running state a successful action should lead to, or nil for removal (the container should disappear).
    public static func expectedRunning(after action: DockerCommandAction) -> Bool? {
        switch action {
        case .start, .restart, .unpause: return true
        case .stop: return false
        case .remove: return nil
        }
    }

    /// `listReadAt` is when the list on screen was asked for, nil before the first one.
    public static func outcome(
        after action: DockerCommandAction, endedAt: Date, listReadAt: Date?, listedRunning: Bool
    ) -> ContainerActionVerification {
        guard let expected = expectedRunning(after: action), expected != listedRunning else { return .confirmed }
        guard let listReadAt, listReadAt >= endedAt else { return .waiting }
        return .differs
    }

    /// What to say when the list shows another state than the action should have led to.
    public static func differenceText(after action: DockerCommandAction, state: String) -> String {
        let done: String
        switch action {
        case .start: done = "started"
        case .restart: done = "restarted"
        case .unpause: done = "resumed"
        case .stop: done = "stopped"
        case .remove: done = "removed"
        }
        return "The container was \(done) and is now \(state.lowercased())"
    }
}
