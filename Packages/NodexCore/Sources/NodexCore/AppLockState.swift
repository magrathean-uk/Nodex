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
    public var isCovered: Bool { isLocked || awaySince != nil }

    public mutating func setEnabled(_ enabled: Bool) {
        self = AppLockState(enabled: enabled)
    }

    /// The return passes through inactive again, so only the first change of an absence sets the time.
    public mutating func sceneDidLeaveActive(toBackground: Bool, at now: ContinuousClock.Instant) {
        guard isEnabled else { return }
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
