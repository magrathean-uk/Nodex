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
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 10, expectedInterval: 5) == .delayed)
    }

    @Test
    func veryLateUpdateIsStale() {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 20, expectedInterval: 5) == .stale)
    }

    // MARK: - freshnessState boundaries

    @Test
    func freshnessStateBoundaryAtOnePointFiveTimesIntervalIsLive() {
        // Inclusive `<=` at 1.5x boundary. Pad against an off-by-one regression.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 7.5, expectedInterval: 5) == .live)
    }

    @Test
    func freshnessStateBoundaryAtThreeTimesIntervalIsDelayed() {
        // Inclusive `<=` at 3x boundary.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 15, expectedInterval: 5) == .delayed)
    }

    @Test
    func freshnessStateClampsZeroIntervalToOne() {
        // expectedInterval=0 is clamped to 1; age=2 falls in (1.5, 3] → .delayed.
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: 2, expectedInterval: 0) == .delayed)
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

    // MARK: - freshnessWindow

    @Test
    func freshnessWindowIsAtLeastThirtySeconds() {
        // Even with a tiny poll interval, the freshness window cannot fall below
        // 30s — protects against flapping `.stale` states on fast polls.
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: 1) == 30)
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: 5) == 30)
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: 0) == 30)
    }

    @Test
    func freshnessWindowScalesAtThreeTimesPollInterval() {
        // For slower polls, window scales to 3x the cadence so a single missed
        // poll still reads as live.
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: 20) == 60)
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: 60) == 180)
    }

    @Test
    func freshnessWindowClampsNegativePollInterval() {
        // Pathological negative interval → still 30s floor.
        #expect(PollingLifecyclePolicy.freshnessWindow(forPollInterval: -10) == 30)
    }

    // MARK: - appFreshnessState

    @Test
    func appFreshnessStateNilLastUpdatedIsUnavailable() {
        #expect(
            PollingLifecyclePolicy.appFreshnessState(
                lastUpdated: nil,
                now: Date(),
                pollInterval: 5
            ) == .unavailable
        )
    }

    @Test
    func appFreshnessStateRecentUpdateIsLive() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recent = now.addingTimeInterval(-5)  // 5s ago, well inside 30s window
        #expect(
            PollingLifecyclePolicy.appFreshnessState(
                lastUpdated: recent,
                now: now,
                pollInterval: 5
            ) == .live
        )
    }

    @Test
    func appFreshnessStateOldUpdateIsStale() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-120)  // 2 min ago, beyond 30s window
        #expect(
            PollingLifecyclePolicy.appFreshnessState(
                lastUpdated: old,
                now: now,
                pollInterval: 5
            ) == .stale
        )
    }

    @Test
    func appFreshnessStateClampsFutureLastUpdatedToZeroAge() {
        // Future timestamp (clock skew) reads as live — age clamped to 0.
        let now = Date(timeIntervalSince1970: 1_000_000)
        let future = now.addingTimeInterval(60)
        #expect(
            PollingLifecyclePolicy.appFreshnessState(
                lastUpdated: future,
                now: now,
                pollInterval: 5
            ) == .live
        )
    }

    @Test
    func appFreshnessStateAtBoundaryIsStale() {
        // age == window → `>=` predicate flips to .stale (not .live).
        let now = Date(timeIntervalSince1970: 1_000_000)
        let atBoundary = now.addingTimeInterval(-30)  // exactly 30s ago, the floor window
        #expect(
            PollingLifecyclePolicy.appFreshnessState(
                lastUpdated: atBoundary,
                now: now,
                pollInterval: 5
            ) == .stale
        )
    }
}
