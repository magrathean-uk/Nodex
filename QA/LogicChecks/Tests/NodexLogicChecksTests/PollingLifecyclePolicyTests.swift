import Foundation
import Testing
@testable import NodexLogicChecks

struct PollingLifecyclePolicyTests {
    // MARK: - freshnessState

    @Test(arguments: [
        // No timestamp.
        (nil, 5, .unavailable),
        (4, 5, .live),
        (11, 5, .delayed),
        (21, 5, .stale),
        // The limit at 1.5x the interval is inclusive.
        (30, 20, .live),
        (30.1, 20, .delayed),
        // The limit at 3x the interval is inclusive.
        (60, 20, .delayed),
        (60.1, 20, .stale),
        // Room for the reads must not hide that they stopped.
        (8, 2, .delayed),
        (15, 2, .stale),
        // An interval of 0 is clamped to 1, which is live up to 6 s and delayed up to 12 s.
        (6, 0, .live),
        (7, 0, .delayed),
        // A negative interval is clamped too.
        (1, -10, .live),
        // A negative age (clock skew) counts as fresh.
        (-100, 5, .live),
    ] as [(age: Double?, interval: Double, state: PollingFreshnessState)])
    func freshnessTable(row: (age: Double?, interval: Double, state: PollingFreshnessState)) {
        #expect(PollingLifecyclePolicy.freshnessState(lastUpdatedAge: row.age, expectedInterval: row.interval) == row.state)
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

    // MARK: - jitteredInterval

    @Test(arguments: [
        // No randomness returns the base.
        (10, 0.2, 0, 10),
        // Positive randomness lengthens, negative shortens.
        (10, 0.2, 1, 12),
        (10, 0.2, -1, 8),
        // A jitter fraction above 1 is clamped to 1.
        (10, 5, 1, 20),
        // A negative jitter fraction means no jitter.
        (10, -0.5, 1, 10),
        // The random factor is clamped to -1...1.
        (10, 0.2, 5, 12),
        (10, 0.2, -5, 8),
        // A negative base must not give a negative sleep.
        (-5, 0.2, 1, 0),
    ] as [(base: Double, fraction: Double, random: Double, expected: Double)])
    func jitterTable(row: (base: Double, fraction: Double, random: Double, expected: Double)) {
        let interval = PollingLifecyclePolicy.jitteredInterval(
            base: row.base, jitterFraction: row.fraction, randomFactor: row.random)
        #expect(interval == row.expected)
    }
}
