/// Decides when App Lock covers the app, when it locks and when to ask for authentication.
/// Times come from `ContinuousClock`: it keeps counting during sleep and cannot be set back.
public struct AppLockState: Equatable, Sendable {
    public static let gracePeriod: Duration = .seconds(30)

    public private(set) var isEnabled: Bool
    /// Only a successful authentication, or turning App Lock off, clears this.
    public private(set) var isLocked: Bool
    /// When the scene left the active state; set once per absence.
    private var awaySince: ContinuousClock.Instant?
    private var wasInBackground = false

    /// Starts locked when App Lock is on, so nothing shows before the first unlock.
    public init(enabled: Bool) {
        isEnabled = enabled
        isLocked = enabled
    }

    /// True while the content must be hidden: locked, or away from the active state (app switcher picture).
    public var isCovered: Bool { isLocked || (isEnabled && awaySince != nil) }

    /// The setting is turned on after an authentication in one window. A window in use stays open; one in the
    /// background locks, because whoever returns to it later has not authenticated.
    public mutating func setEnabled(_ enabled: Bool, at now: ContinuousClock.Instant) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        isLocked = enabled && wasInBackground
        // The time that authentication took is not time away.
        if awaySince != nil { awaySince = now }
    }

    /// The return passes through inactive again, so only the first change of an absence sets the time. An
    /// absence counts with App Lock off too: another window may turn it on meanwhile.
    public mutating func sceneDidLeaveActive(toBackground: Bool, at now: ContinuousClock.Instant) {
        awaySince = awaySince ?? now
        if toBackground { wasInBackground = true }
    }

    /// Returns true when authentication should be asked for now. The authentication prompt makes the scene
    /// inactive itself, so its own end never asks again.
    public mutating func sceneDidBecomeActive(at now: ContinuousClock.Instant) -> Bool {
        let wasLocked = isLocked
        let returnedFromBackground = wasInBackground
        if isEnabled, let awaySince, awaySince.duration(to: now) >= Self.gracePeriod {
            isLocked = true
        }
        awaySince = nil
        wasInBackground = false
        return isLocked && (!wasLocked || returnedFromBackground)
    }

    /// Authentication can succeed before the scene is active again; the time it took is not time away.
    public mutating func unlock(at now: ContinuousClock.Instant) {
        isLocked = false
        if awaySince != nil { awaySince = now }
    }
}
