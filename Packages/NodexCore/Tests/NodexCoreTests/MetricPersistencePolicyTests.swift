import XCTest

@testable import NodexCore

/// Pure-logic coverage for `MetricPersistencePolicy.shouldPersist`, which decides
/// for every poll whether a history row is stored. `HistoryRetentionPolicyTests`
/// covers what is kept afterwards.
final class MetricPersistencePolicyTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_000_000)

    private func snapshot(
        cpu: Double = 50,
        mem: Double = 50,
        disk: Double = 50,
        rx: Int64 = 0,
        tx: Int64 = 0
    ) -> MetricPersistenceSnapshot {
        MetricPersistenceSnapshot(
            cpuUsage: cpu,
            memoryUsage: mem,
            diskUsage: disk,
            networkRxBytes: rx,
            networkTxBytes: tx
        )
    }

    // MARK: - shouldPersist: first-persist semantics

    func testFirstPersistAlwaysAcceptedWhenNoPrior() {
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: baseTime,
                lastPersistedAt: nil,
                current: snapshot(),
                previous: nil
            )
        )
    }

    func testFirstPersistRejectedOnNonFiniteCPU() {
        // Defensive: NaN/Inf must not be persisted (would corrupt stats).
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: baseTime,
                lastPersistedAt: nil,
                current: snapshot(cpu: .nan),
                previous: nil
            )
        )
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: baseTime,
                lastPersistedAt: nil,
                current: snapshot(cpu: .infinity),
                previous: nil
            )
        )
    }

    func testFirstPersistRejectedOnNonFiniteMemoryOrDisk() {
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: baseTime,
                lastPersistedAt: nil,
                current: snapshot(mem: .nan),
                previous: nil
            )
        )
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: baseTime,
                lastPersistedAt: nil,
                current: snapshot(disk: .nan),
                previous: nil
            )
        )
    }

    // MARK: - shouldPersist: minimum-interval gate

    func testRejectedWithinMinimumInterval() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(5)  // < 10s default
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 90),
                previous: snapshot(cpu: 10)
            )
        )
    }

    func testAcceptedExactlyAtMinimumIntervalWithLargeDelta() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(10)  // == minimum default
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 90),
                previous: snapshot(cpu: 10)
            )
        )
    }

    // MARK: - shouldPersist: force-interval override

    func testForceIntervalAcceptedRegardlessOfTinyDelta() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(60)  // == forceInterval default
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 50.001),
                previous: snapshot(cpu: 50)
            )
        )
    }

    // MARK: - shouldPersist: a clock that was set back (issue #275)

    func testRowsAreWrittenAtOnceAfterTheClockWasSetBack() {
        func persists(cpu: Double, after offset: TimeInterval) -> Bool {
            MetricPersistencePolicy.shouldPersist(
                now: baseTime, lastPersistedAt: baseTime.addingTimeInterval(-offset),
                current: snapshot(cpu: cpu), previous: snapshot(cpu: 50))
        }
        XCTAssertTrue(persists(cpu: 50, after: -600))
        XCTAssertTrue(persists(cpu: 50, after: -61))
        XCTAssertFalse(persists(cpu: 90, after: -60), "a small correction keeps the interval")
        XCTAssertFalse(persists(cpu: 90, after: 9.9))
        XCTAssertTrue(persists(cpu: 90, after: 10))
        XCTAssertFalse(persists(cpu: 50, after: 59.9))
        XCTAssertTrue(persists(cpu: 50, after: 60))
    }

    // MARK: - shouldPersist: percent-delta semantics

    func testAcceptedOnCPUDeltaAboveThreshold() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(15)
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 53),  // +3 from previous
                previous: snapshot(cpu: 50),
                percentDelta: 2.0
            )
        )
    }

    func testRejectedOnAllDeltasBelowThreshold() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(15)
        XCTAssertFalse(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 51, mem: 51, disk: 51),
                previous: snapshot(cpu: 50, mem: 50, disk: 50),
                percentDelta: 2.0
            )
        )
    }

    func testAcceptedOnMemoryDeltaEvenIfCPUStable() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(15)
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 50, mem: 53),
                previous: snapshot(cpu: 50, mem: 50)
            )
        )
    }

    func testAcceptedOnDiskDeltaEvenIfCPUMemStable() {
        let last = baseTime
        let now = baseTime.addingTimeInterval(15)
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(cpu: 50, mem: 50, disk: 53),
                previous: snapshot(cpu: 50, mem: 50, disk: 50)
            )
        )
    }

    func testFirstSampleAfterTimerEvenWithNoPrior() {
        // After lastPersistedAt expires the gate but `previous` is nil
        // (e.g. fresh app launch with one stale db row), accept.
        let last = baseTime
        let now = baseTime.addingTimeInterval(15)
        XCTAssertTrue(
            MetricPersistencePolicy.shouldPersist(
                now: now,
                lastPersistedAt: last,
                current: snapshot(),
                previous: nil
            )
        )
    }
}
