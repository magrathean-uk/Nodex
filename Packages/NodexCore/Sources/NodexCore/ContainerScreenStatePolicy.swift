import Foundation

/// What the container screen shows. Each case has its own display, so none can stand in for another.
public enum ContainerScreenState: Equatable, Sendable {
    /// Capabilities are not known yet; the runtime may still turn out to be present.
    case checking
    /// The check for a runtime ended with an error and is not repeated by itself.
    case checkFailed(String)
    /// Nothing is running that could fill the screen.
    case notConnected
    case runtimeAbsent
    /// Sudo refused the first list.
    case permissionUnavailable
    /// The runtime is installed, but its daemon does not answer.
    case runtimeUnreachable(String)
    case firstLoad
    case firstLoadFailed(String)
    case noContainers
    case noContainersAfterError(String)
    case noMatches
    /// Containers to show; `refreshError` is set when the latest refresh failed and the list is retained.
    case content(refreshError: String?)
}

/// Podman keeps every user's containers apart: whether a list covers root's as well.
public enum ContainerRootListing: Equatable, Sendable {
    /// One daemon serves the whole server.
    case sharedDaemon
    /// The list was read as root and holds root's containers only.
    case rootOnly
    /// The login user's containers and root's are both listed.
    case included
    /// Only the login user's are listed, because Nodex has no sudo access.
    case notRead
    /// Only the login user's are listed, because reading root's failed.
    case failed(String)
}

public enum ContainerScreenStatePolicy {
    public static func state(
        isConnected: Bool,
        capabilitiesKnown: Bool,
        isCheckingCapabilities: Bool,
        checkError: String?,
        hasRuntime: Bool,
        hasLoadedContainers: Bool,
        totalCount: Int,
        visibleCount: Int,
        refreshError: String?
    ) -> ContainerScreenState {
        guard capabilitiesKnown else {
            guard isConnected else { return .notConnected }
            if let checkError, !isCheckingCapabilities { return .checkFailed(checkError) }
            return .checking
        }
        guard hasRuntime else { return .runtimeAbsent }
        guard totalCount > 0 else {
            guard isConnected else { return .notConnected }
            guard let refreshError else { return hasLoadedContainers ? .noContainers : .firstLoad }
            switch ContainerRuntimeFailure(message: refreshError) {
            case .sudoRefused where !hasLoadedContainers: return .permissionUnavailable
            case .unreachable: return .runtimeUnreachable(refreshError)
            default:
                return hasLoadedContainers
                    ? .noContainersAfterError(refreshError) : .firstLoadFailed(refreshError)
            }
        }
        if visibleCount == 0 { return .noMatches }
        return .content(refreshError: refreshError)
    }

    /// Polling may start only once detection finished and found a runtime the app can read.
    public static func canPoll(
        capabilitiesKnown: Bool, hasRuntime: Bool, runtimeNeedsSudo: Bool, sudoAvailable: Bool
    ) -> Bool {
        capabilitiesKnown && hasRuntime && (!runtimeNeedsSudo || sudoAvailable)
    }

    /// The detected runtime's name; both names while detection has not decided.
    public static func runtimeName(isPodman: Bool?) -> String {
        switch isPodman {
        case .some(true): return "Podman"
        case .some(false): return "Docker"
        case .none: return "Docker or Podman"
        }
    }

    /// What an empty list means, without claiming more than was read.
    public static func emptyListText(runtimeName: String, rootListing: ContainerRootListing, username: String) -> String {
        switch rootListing {
        case .sharedDaemon:
            return "No \(runtimeName) containers found on this server."
        case .rootOnly:
            return "No \(runtimeName) containers found for root. Containers of other users are not shown."
        case .included:
            return "No \(runtimeName) containers found for \(username) or root."
        case .notRead, .failed:
            return "No \(runtimeName) containers found for \(username)."
        }
    }

    /// Said beside a list that leaves root's containers out; nil when it does not.
    public static func rootListingNote(_ rootListing: ContainerRootListing, username: String) -> String? {
        switch rootListing {
        case .sharedDaemon, .rootOnly, .included:
            return nil
        case .notRead:
            return "Only the containers of \(username) are listed. Nodex needs sudo to list those of root."
        case .failed(let message):
            return "Only the containers of \(username) are listed. Those of root could not be read: \(message)"
        }
    }
}
