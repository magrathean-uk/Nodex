import Foundation

/// How long an action may take before Nodex gives up on its answer. Too short a limit reports a slow stop that
/// worked as an unknown outcome.
public enum ActionTimeoutPolicy {
    /// systemd gives a unit 90 seconds to stop, and as long again to start, before it gives up on it.
    private static let systemdLimit: TimeInterval = 90
    private static let margin: TimeInterval = 10

    public static func service(action: String) -> TimeInterval {
        switch action {
        case "start", "stop": return systemdLimit + margin
        case "restart": return 2 * systemdLimit + margin
        default: return 30
        }
    }

    /// A container can be given a longer time to stop than the 10 seconds that are usual.
    public static func container(action: DockerCommandAction) -> TimeInterval {
        switch action {
        case .stop, .restart: return 100
        case .start, .unpause, .remove: return 30
        }
    }
}
