import Foundation

public enum AppLockPolicy {
    public static func shouldLock(
        enabled: Bool,
        backgroundedAt: Date?,
        now: Date = .now,
        graceSeconds: TimeInterval = 30
    ) -> Bool {
        guard enabled, let backgroundedAt else { return false }
        return now.timeIntervalSince(backgroundedAt) >= max(0, graceSeconds)
    }
}
