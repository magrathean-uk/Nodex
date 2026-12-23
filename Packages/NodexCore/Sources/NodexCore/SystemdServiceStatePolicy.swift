import Foundation

public enum CanonicalSystemdServiceState: Equatable, Sendable {
    case running
    case failed
    case stopped
    case other(String)
}

public enum SystemdServiceStatePolicy {
    public static func classify(
        load: String,
        active: String,
        sub: String,
        result: String? = nil,
        preferredFailed: Bool = false
    ) -> CanonicalSystemdServiceState {
        if preferredFailed {
            return .failed
        }

        let loadLower = load.lowercased()
        let activeLower = active.lowercased()
        let subLower = sub.lowercased()
        let resultLower = result?.lowercased() ?? ""

        if isFailure(active: activeLower, sub: subLower, result: resultLower) {
            return .failed
        }

        if isRunning(active: activeLower, sub: subLower) {
            return .running
        }

        // The active state decides before the substate: `stop-sigterm` still has a live process.
        if let transition = transitionLabel(active: activeLower) {
            return .other(transition.lowercased())
        }

        if loadLower == "masked" {
            return .other("masked")
        }

        if isStopped(load: loadLower, active: activeLower, sub: subLower) {
            return .stopped
        }

        let label = firstNonEmpty(sub, active, load, result)
        return .other(label.isEmpty ? "unknown" : label)
    }

    /// What a unit is doing while it is between two states, or nil when it is in none.
    public static func transitionLabel(active: String) -> String? {
        switch active.lowercased() {
        case "activating": return "Starting"
        case "deactivating": return "Stopping"
        case "reloading", "refreshing": return "Reloading"
        default: return nil
        }
    }

    /// `list-units --all` also prints names that another unit only mentions. Nothing is installed under such a
    /// name, so it is no service of the server. A unit whose file was removed while it runs or has failed counts.
    public static func isNotInstalled(load: String, active: String) -> Bool {
        load.lowercased() == "not-found" && ["", "inactive"].contains(active.lowercased())
    }

    /// Whether `systemctl is-active` answered with a state. Anything else it prints is an error message.
    public static func isActiveStateWord(_ text: String) -> Bool {
        [
            "active", "reloading", "refreshing", "inactive", "failed", "activating", "deactivating", "maintenance",
        ].contains(text)
    }

    private static func isFailure(active: String, sub: String, result: String) -> Bool {
        if active == "failed" || sub == "failed" || sub == "auto-restart" || sub == "auto-restart-queued" {
            return true
        }

        return [
            "exit-code",
            "signal",
            "core-dump",
            "watchdog",
            "timeout",
            "oom-kill",
            "start-limit-hit",
            "resources"
        ].contains(result)
    }

    /// A unit with a live process. A one-shot that finished (`active (exited)`) is healthy but runs
    /// nothing, so it is reported as `exited`, not counted as running. A reload keeps the process alive.
    private static func isRunning(active: String, sub: String) -> Bool {
        if active == "reloading" || active == "refreshing" { return true }
        guard active == "active" else { return false }
        return [
            "running",
            "listening",
            "waiting"
        ].contains(sub)
    }

    private static func isStopped(load: String, active: String, sub: String) -> Bool {
        ["inactive", "maintenance"].contains(active) || sub == "dead" || load == "not-found"
    }

    private static func firstNonEmpty(_ values: String?...) -> String {
        for value in values {
            guard let value else { continue }
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }

        return ""
    }
}
