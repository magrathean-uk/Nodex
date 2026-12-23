import Foundation
import Testing
@testable import NodexLogicChecks

struct PollingLifecyclePolicyTests {
    @Test
    func missingTimestampIsUnavailable() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: nil, expectedInterval: 5) == .unavailable)
    }

    @Test
    func recentUpdateIsLive() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 4, expectedInterval: 5) == .live)
    }

    @Test
    func moderatelyLateUpdateIsDelayed() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 11, expectedInterval: 5) == .delayed)
    }

    @Test
    func veryLateUpdateIsStale() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 21, expectedInterval: 5) == .stale)
    }

    // MARK: - freshnessState boundaries

    @Test
    func freshnessStateBoundaryAtOnePointFiveTimesIntervalIsLive() {
        // Inclusive `<=` at 1.5x boundary. Pad against an off-by-one regression.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 30, expectedInterval: 20) == .live)
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 30.1, expectedInterval: 20) == .delayed)
    }

    @Test
    func freshnessStateBoundaryAtThreeTimesIntervalIsDelayed() {
        // Inclusive `<=` at 3x boundary.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 60, expectedInterval: 20) == .delayed)
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 60.1, expectedInterval: 20) == .stale)
    }

    /// The poll loop waits a jittered interval and then reads, so just before a reading arrives the one before it is
    /// as old as that wait and two reads, and once a minute the slow commands run in between. That is a server
    /// that answers normally, at every interval the setting offers.
    @Test
    func aServerThatAnswersStaysLiveAtEveryInterval() {
        let twoReadsAndTheSlowCommands: TimeInterval = 2 * 0.75 + 1.4
        for interval in stride(from: 2.0, through: 120.0, by: 1.0) {
            let age = PollingLifecyclePolicy.jitteredInterval(base: interval, randomFactor: 1) + twoReadsAndTheSlowCommands
            #expect(
                PollingLifecyclePolicy.freshnessState(lastUpdatedAge: age, expectedInterval: interval) == .live,
                "interval \(interval)")
        }
    }

    /// Room for the reads must not hide that they stopped.
    @Test
    func readingsThatStoppedTurnStaleAtAShortInterval() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 8, expectedInterval: 2) == .delayed)
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 15, expectedInterval: 2) == .stale)
    }

    @Test
    func freshnessStateClampsZeroIntervalToOne() {
        // expectedInterval=0 is clamped to 1, which is live up to 6 s and delayed up to 12 s.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 6, expectedInterval: 0) == .live)
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 7, expectedInterval: 0) == .delayed)
    }

    @Test
    func freshnessStateClampsNegativeIntervalToOne() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 1, expectedInterval: -10) == .live)
    }

    @Test
    func freshnessStateClampsNegativeAgeToZero() {
        // Pathological negative age (clock skew) treated as fresh, not stale.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: -100, expectedInterval: 5) == .live)
    }

    // MARK: - jitteredInterval

    @Test
    func jitteredIntervalNoRandomReturnsBase() {
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 0.2, randomFactor: 0) == 10)
    }

    @Test
    func jitteredIntervalPositiveRandomLengthens() {
        // 10 + 10 * 0.2 * 1.0 = 12.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 0.2, randomFactor: 1) == 12)
    }

    @Test
    func jitteredIntervalNegativeRandomShortens() {
        // 10 + 10 * 0.2 * -1.0 = 8.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 0.2, randomFactor: -1) == 8)
    }

    @Test
    func jitteredIntervalClampsJitterFractionAboveOne() {
        // jitterFraction > 1 must not produce -infinity / explosion; clamp to 1.
        // 10 + 10 * 1.0 * 1.0 = 20.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 5, randomFactor: 1) == 20)
    }

    @Test
    func jitteredIntervalClampsNegativeJitterToZero() {
        // Negative jitter → no jitter at all (clamped to 0).
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: -0.5, randomFactor: 1) == 10)
    }

    @Test
    func jitteredIntervalClampsRandomFactorOutsideUnitInterval() {
        // randomFactor > 1 clamped to 1.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 0.2, randomFactor: 5) == 12)
        // randomFactor < -1 clamped to -1.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, jitterFraction: 0.2, randomFactor: -5) == 8)
    }

    @Test
    func jitteredIntervalClampsNegativeBaseToZero() {
        // Negative base → 0 — caller passing nonsense shouldn't get a negative
        // sleep duration.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: -5, jitterFraction: 0.2, randomFactor: 1) == 0)
    }

    @Test
    func jitteredIntervalUsesDefaultJitterOfTwentyPercent() {
        // Default jitterFraction is 0.2 — implicit contract for callers who don't
        // pass a jitter argument.
        #expect(PollingLifecyclePolicy.jitteredInterval(base: 10, randomFactor: 1) == 12)
    }
}
