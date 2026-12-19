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

        if isStopped(load: loadLower, active: activeLower, sub: subLower) {
            return .stopped
        }

        let label = firstNonEmpty(sub, active, load, result)
        return .other(label.isEmpty ? "unknown" : label)
    }

    private static func isFailure(active: String, sub: String, result: String) -> Bool {
        if active == "failed" || sub == "failed" || sub == "auto-restart" {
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
    /// nothing, so it is reported as `exited`, not counted as running.
    private static func isRunning(active: String, sub: String) -> Bool {
        guard active == "active" else { return false }
        return [
            "running",
            "listening",
            "waiting",
            "reloading"
        ].contains(sub)
    }

    private static func isStopped(load: String, active: String, sub: String) -> Bool {
        if ["inactive", "deactivating", "maintenance"].contains(active) {
            return true
        }

        if [
            "dead",
            "stop",
            "stop-sigterm",
            "stop-post",
            "final-sigterm",
            "final-watchdog"
        ].contains(sub) {
            return true
        }

        return ["not-found", "masked"].contains(load)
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
