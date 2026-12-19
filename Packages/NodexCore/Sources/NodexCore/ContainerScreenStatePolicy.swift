import Foundation

/// What the container screen shows. Each case has its own display, so none can stand in for another.
public enum ContainerScreenState: Equatable, Sendable {
    /// Capabilities are not known yet; the runtime may still turn out to be present.
    case checking
    case runtimeAbsent
    /// The runtime needs sudo and no sudo access is available.
    case permissionUnavailable
    case firstLoad
    case firstLoadFailed(String)
    case noContainers
    case noContainersAfterError(String)
    case noMatches
    /// Containers to show; `refreshError` is set when the latest refresh failed and the list is retained.
    case content(refreshError: String?)
}

public enum ContainerScreenStatePolicy {
    public static func state(
        capabilitiesKnown: Bool,
        hasRuntime: Bool,
        runtimeNeedsSudo: Bool,
        sudoAvailable: Bool,
        hasLoadedContainers: Bool,
        totalCount: Int,
        visibleCount: Int,
        refreshError: String?
    ) -> ContainerScreenState {
        guard capabilitiesKnown else { return .checking }
        guard hasRuntime else { return .runtimeAbsent }
        if runtimeNeedsSudo && !sudoAvailable { return .permissionUnavailable }
        if !hasLoadedContainers && totalCount == 0 {
            if let refreshError { return .firstLoadFailed(refreshError) }
            return .firstLoad
        }
        if totalCount == 0 {
            if let refreshError { return .noContainersAfterError(refreshError) }
            return .noContainers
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
}
