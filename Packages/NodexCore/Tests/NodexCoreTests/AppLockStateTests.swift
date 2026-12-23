import Testing

@testable import NodexCore

struct AppLockStateTests {
    private let start = ContinuousClock.now

    private func at(_ seconds: Int) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }

    private func unlocked() -> AppLockState {
        var lock = AppLockState(enabled: true)
        lock.unlock(at: start)
        return lock
    }

    @Test func startsLockedOnlyWhenEnabled() {
        #expect(AppLockState(enabled: true).isLocked)
        #expect(AppLockState(enabled: true).isCovered)
        #expect(!AppLockState(enabled: false).isCovered)
    }

    /// The system reports inactive again just before active on the way back.
    @Test func returnThroughInactiveDoesNotRestartTheTime() {
        var lock = unlocked()
        lock.sceneDidLeaveActive(toBackground: false, at: at(0))
        lock.sceneDidLeaveActive(toBackground: true, at: at(1))
        lock.sceneDidLeaveActive(toBackground: false, at: at(60))
        let asks = lock.sceneDidBecomeActive(at: at(60))
        #expect(asks)
        #expect(lock.isLocked)
    }

    @Test func gracePeriodEndsAtThirtySeconds() {
        for (seconds, locks) in [(29, false), (30, true)] {
            var lock = unlocked()
            lock.sceneDidLeaveActive(toBackground: true, at: at(0))
            let asks = lock.sceneDidBecomeActive(at: at(seconds))
            #expect(asks == locks)
            #expect(lock.isLocked == locks)
            #expect(lock.isCovered == locks)
        }
    }

    @Test func shortAbsencesDoNotAddUp() {
        var lock = unlocked()
        lock.sceneDidLeaveActive(toBackground: true, at: at(0))
        _ = lock.sceneDidBecomeActive(at: at(20))
        lock.sceneDidLeaveActive(toBackground: true, at: at(40))
        _ = lock.sceneDidBecomeActive(at: at(50))
        #expect(!lock.isLocked)
    }

    @Test func contentIsCoveredAsSoonAsTheSceneLeavesActive() {
        var lock = unlocked()
        #expect(!lock.isCovered)
        lock.sceneDidLeaveActive(toBackground: false, at: at(0))
        #expect(lock.isCovered)
        #expect(!lock.isLocked)
    }

    /// Entering a passcode can take longer than the grace period.
    @Test func slowAuthenticationDoesNotLockAgain() {
        var lock = AppLockState(enabled: true)
        lock.sceneDidLeaveActive(toBackground: false, at: at(0))
        lock.unlock(at: at(45))
        #expect(lock.isCovered)
        let asks = lock.sceneDidBecomeActive(at: at(46))
        #expect(!asks)
        #expect(!lock.isCovered)
    }

    @Test func cancelledPromptStaysLockedWithoutAskingAgain() {
        var lock = AppLockState(enabled: true)
        lock.sceneDidLeaveActive(toBackground: false, at: at(0))
        let asksAfterCancel = lock.sceneDidBecomeActive(at: at(45))
        #expect(!asksAfterCancel)
        #expect(lock.isLocked)
        lock.sceneDidLeaveActive(toBackground: true, at: at(50))
        let asksOnReturn = lock.sceneDidBecomeActive(at: at(55))
        #expect(asksOnReturn)
        #expect(lock.isLocked)
    }

    @Test func switchedOffItNeverCoversOrLocks() {
        var lock = AppLockState(enabled: true)
        lock.setEnabled(false, at: at(0))
        #expect(!lock.isCovered)
        lock.sceneDidLeaveActive(toBackground: true, at: at(0))
        #expect(!lock.isCovered)
        let asks = lock.sceneDidBecomeActive(at: at(600))
        #expect(!asks)
        #expect(!lock.isLocked)
    }

    /// Authentication comes first and can take longer than the grace period.
    @Test func turningItOnKeepsTheWindowInUseOpen() {
        var lock = AppLockState(enabled: false)
        lock.sceneDidLeaveActive(toBackground: false, at: at(0))
        #expect(!lock.isCovered)
        lock.setEnabled(true, at: at(45))
        #expect(lock.isCovered)
        #expect(!lock.isLocked)
        let asks = lock.sceneDidBecomeActive(at: at(46))
        #expect(!asks)
        #expect(!lock.isCovered)
    }

    /// With several windows the setting changes for all, but only one was authenticated.
    @Test func turningItOnLocksAWindowInTheBackground() {
        var lock = AppLockState(enabled: false)
        lock.sceneDidLeaveActive(toBackground: true, at: at(0))
        lock.setEnabled(true, at: at(10))
        #expect(lock.isLocked)
        #expect(lock.isCovered)
        let asks = lock.sceneDidBecomeActive(at: at(12))
        #expect(asks)
        #expect(lock.isLocked)
    }

    @Test func settingTheSameValueAgainChangesNothing() {
        var lock = AppLockState(enabled: true)
        lock.setEnabled(true, at: at(0))
        #expect(lock.isLocked)
        lock.unlock(at: at(1))
        lock.sceneDidLeaveActive(toBackground: true, at: at(2))
        lock.setEnabled(true, at: at(40))
        let asks = lock.sceneDidBecomeActive(at: at(41))
        #expect(asks)
    }
}
