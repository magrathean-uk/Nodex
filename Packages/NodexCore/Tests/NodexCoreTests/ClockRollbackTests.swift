import Foundation
import Testing
@testable import NodexCore

/// Issue #275: the clock was ahead and is set back. Dates written before the correction lie in the future, and an
/// age counted from them is negative, which every "less than" limit takes for fresh. `ClockPolicy` allows a minute.
struct ClockRollbackTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 86_400
    private let rule = UUID()

    private func at(_ offset: TimeInterval) -> Date { now.addingTimeInterval(offset) }

    // MARK: Alerts

    private func finding(_ severity: HealthRuleSeverity) -> HealthFinding {
        HealthFinding(ruleID: rule, title: "CPU threshold", message: "m", severity: severity)
    }

    private func decide(
        _ severity: HealthRuleSeverity?, firing: [String: FiringAlert] = [:],
        memory: [String: RecoveredAlertMemory] = [:], at date: Date? = nil
    ) -> BackgroundAlertDecision {
        AlertDeliveryPolicy.decide(
            findings: severity.map { [finding($0)] } ?? [], previouslyFiring: firing, overrides: [:],
            recentlyRecovered: memory, now: date ?? now)
    }

    private func recovered(_ offset: TimeInterval, notified: TimeInterval) -> [String: RecoveredAlertMemory] {
        [finding(.warning).id: RecoveredAlertMemory(
            notifiedSeverity: .warning, lastNotifiedAt: at(notified), recoveredAt: at(offset))]
    }

    @Test(arguments: [
        (86_400.0, true), (61, true), (60, false), (0, false), (-599, false), (-600, true),
    ])
    func onlyARecentRecoveryHoldsBackANotification(offset: TimeInterval, notifies: Bool) {
        let decision = decide(.warning, memory: recovered(offset, notified: min(offset, 0) - 60))
        #expect(decision.notify.isEmpty != notifies)
    }

    @Test func aNotificationDatedAheadHoldsNothingBack() {
        #expect(decide(.warning, memory: recovered(-60, notified: day)).notify.count == 1)
        #expect(decide(.warning, memory: recovered(-60, notified: -120)).notify.isEmpty)
    }

    @Test(arguments: [
        (86_400.0, true), (61, true), (60, false), (-599, false), (-600, true),
    ])
    func onlyARecentNotificationHoldsBackAnEscalation(offset: TimeInterval, notifies: Bool) {
        // Critical was notified, then the fault eased to a warning, and now it is critical again.
        let firing = [finding(.warning).id: FiringAlert(
            ruleID: rule, title: "CPU threshold", severity: .warning, notifiedSeverity: .critical,
            lastNotifiedAt: at(offset))]
        #expect(decide(.critical, firing: firing).notify.isEmpty != notifies)
    }

    /// The memory of a recovery is dropped once it is ahead, and the notification that follows is dated right, so
    /// the next checks behave as always.
    @Test func afterTheRollbackOneNotificationIsEnough() {
        let quiet = decide(nil, memory: recovered(day, notified: day))
        #expect(quiet.newRecentlyRecovered.isEmpty)
        let first = decide(.warning, memory: recovered(day, notified: day))
        #expect(first.notify.count == 1)
        #expect(first.newFiring[finding(.warning).id]?.lastNotifiedAt == now)
        let second = decide(
            .warning, firing: first.newFiring, memory: first.newRecentlyRecovered, at: at(60))
        #expect(second.notify.isEmpty)
        let gone = decide(nil, firing: second.newFiring, memory: second.newRecentlyRecovered, at: at(120))
        #expect(gone.recovered.count == 1 && gone.silentRecoveryIDs.isEmpty)
        let again = decide(.warning, firing: gone.newFiring, memory: gone.newRecentlyRecovered, at: at(180))
        #expect(again.notify.isEmpty, "the cooldown holds again")
    }

    // MARK: Fleet

    @Test func aFutureReadingDoesNotHideANewerFailure() {
        let server = UUID()
        var tracker = FleetCheckTracker()
        tracker.recordFailure(.noAnswer, from: server, at: now)
        #expect(tracker.failure(of: server, lastSampleAt: at(day), now: now) == .noAnswer)
        #expect(tracker.failure(of: server, lastSampleAt: at(61), now: now) == .noAnswer)
        // Within the tolerance it is an ordinary newer reading, and so is one that really came later.
        #expect(tracker.failure(of: server, lastSampleAt: at(60), now: now) == nil)
        #expect(tracker.failure(of: server, lastSampleAt: at(30), now: at(30)) == nil)
        #expect(tracker.failure(of: server, lastSampleAt: now, now: now) == nil)

        let servers = [("a", nil), ("b", at(day))].map { name, date in
            FleetUnpolledServer(id: name == "b" ? server : UUID(), name: name, lastSampleAt: date, worst: nil)
        }
        #expect(tracker.failuresFirst(servers, now: now).map(\.name) == ["b", "a"])
    }

    @Test func aGenuineReadingEndsAFailureThatIsDatedAhead() {
        let server = UUID()
        var tracker = FleetCheckTracker()
        tracker.recordFailure(.signInRejected, from: server, at: at(day))
        #expect(tracker.failure(of: server, lastSampleAt: nil, now: now) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: now, now: now) == nil)
        // Both from before the correction: their order still tells which came last.
        #expect(tracker.failure(of: server, lastSampleAt: at(day - 5), now: now) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: at(day + 5), now: now) == nil)
    }

    // MARK: History

    private func persists(_ cpu: Double, after offset: TimeInterval) -> Bool {
        func snapshot(_ cpu: Double) -> MetricPersistenceSnapshot {
            MetricPersistenceSnapshot(
                cpuUsage: cpu, memoryUsage: 50, diskUsage: 50, networkRxBytes: 0, networkTxBytes: 0)
        }
        return MetricPersistencePolicy.shouldPersist(
            now: now, lastPersistedAt: at(-offset), current: snapshot(cpu), previous: snapshot(50))
    }

    @Test func historyIsWrittenAtOnceAfterARollback() {
        #expect(persists(50, after: -600))
        #expect(persists(50, after: -61))
        #expect(!persists(90, after: -60), "a small correction keeps the interval")
        #expect(!persists(90, after: 9.9))
        #expect(persists(90, after: 10))
        #expect(!persists(50, after: 59.9))
        #expect(persists(50, after: 60))
    }

    // MARK: Network and slow readings

    @Test func aSilentStreamGivesTheRatesBackToThePoll() {
        func owns(_ offset: TimeInterval) -> Bool {
            NetworkStreamPolicy.streamOwnsRates(requested: true, lastFrameAt: at(offset), now: now)
        }
        #expect(!owns(600))
        #expect(!owns(61))
        #expect(owns(60))
        #expect(owns(0), "the next frame recovers")
        #expect(owns(-NetworkStreamPolicy.staleAfter))
        #expect(!owns(-NetworkStreamPolicy.staleAfter - 0.1))
        #expect(NetworkStreamPolicy.phase(
            isConnected: true, requested: true, requestedAt: at(600), lastFrameAt: at(600), now: now) == .interrupted)
    }

    @Test func aFutureAddressIsNotCurrentAndIsLookedUpAgain() {
        func display(_ offset: TimeInterval) -> PublicIPDisplay {
            PublicIPPolicy.display(
                enabled: true, isConnected: true, lookupPaused: false,
                record: PublicIPRecord(address: "203.0.113.9", fetchedAt: at(offset)), now: now)
        }
        #expect(display(600) == .cached("203.0.113.9", fetchedAt: at(600)))
        #expect(display(60) == .fresh("203.0.113.9"))
        #expect(display(-PublicIPPolicy.currentFor) == .fresh("203.0.113.9"))

        func isDue(_ offset: TimeInterval?, failed: Bool = false) -> Bool {
            PublicIPPolicy.isLookupDue(
                lastLookupAt: offset.map(at), record: PublicIPRecord(lastAttemptFailed: failed), now: now)
        }
        #expect(isDue(nil))
        #expect(isDue(600))
        #expect(!isDue(60))
        #expect(!isDue(-299))
        #expect(isDue(-300))
        #expect(!isDue(-300, failed: true))
        #expect(isDue(-1_800, failed: true))
    }

    @Test func aFutureSlowReadingIsStale() {
        #expect(MetricReadingPolicy.isStale(observedAt: at(600), now: now))
        #expect(MetricReadingPolicy.isStale(observedAt: at(61), now: now))
        #expect(!MetricReadingPolicy.isStale(observedAt: at(60), now: now))
        #expect(MetricReadingPolicy.rootDisk(percent: 40, observedAt: at(600), now: now)
            == .stale(40, observedAt: at(600)))
    }
}
