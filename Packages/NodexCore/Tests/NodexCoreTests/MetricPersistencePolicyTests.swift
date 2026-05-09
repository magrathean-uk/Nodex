import XCTest

@testable import NodexCore

/// Pure-logic coverage for `MetricPersistencePolicy.shouldPersist` and
/// `HistoryDecimationPolicy`. Both lived in NodexCore without direct
/// tests — these methods are on the hot path for metric retention and
/// history bucketing, so any drift would silently affect storage
/// behavior without breaking visible tests.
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

    // MARK: - HistoryDecimationPolicy: bucket-size boundaries

    func testBucketSize10sUnderOneHour() {
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 0), 10)
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 60), 10)
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 3_599), 10)
    }

    func testBucketSize60sUnderOneDay() {
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 3_600), 60)
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 86_399), 60)
    }

    func testBucketSize300sUnderOneWeek() {
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 86_400), 300)
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 604_799), 300)
    }

    func testBucketSize900sBeyondOneWeek() {
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 604_800), 900)
        XCTAssertEqual(HistoryDecimationPolicy.bucketSize(forAge: 999_999), 900)
    }

    // MARK: - HistoryDecimationPolicy: bucket-start alignment

    func testBucketStartAlignsTo10sUnderOneHour() {
        // age 5min, bucket size 10s. A timestamp at 1_000_000 + 35
        // rounds down to 1_000_030 (the nearest 10s boundary below).
        let now = Date(timeIntervalSince1970: 1_000_000 + 600)  // 10min later
        let date = Date(timeIntervalSince1970: 1_000_000 + 35)
        let bucket = HistoryDecimationPolicy.bucketStart(for: date, now: now)
        XCTAssertEqual(bucket.timeIntervalSince1970, 1_000_030)
    }

    func testBucketStartAlignsTo60sUnderOneDay() {
        // age 2h, bucket size 60s.
        let now = Date(timeIntervalSince1970: 2_000_000)
        let date = Date(timeIntervalSince1970: 2_000_000 - 7_200 + 17)  // 17s past a minute boundary
        let bucket = HistoryDecimationPolicy.bucketStart(for: date, now: now)
        // Expect alignment to the 60s boundary below `date`.
        XCTAssertEqual(
            bucket.timeIntervalSince1970,
            floor((2_000_000.0 - 7_200 + 17) / 60) * 60
        )
        XCTAssertEqual(bucket.timeIntervalSince1970.truncatingRemainder(dividingBy: 60), 0)
    }

    func testBucketStartAlignsTo900sBeyondOneWeek() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let date = Date(timeIntervalSince1970: 10_000_000 - 700_000 + 47)  // > 1w old
        let bucket = HistoryDecimationPolicy.bucketStart(for: date, now: now)
        XCTAssertEqual(bucket.timeIntervalSince1970.truncatingRemainder(dividingBy: 900), 0)
        XCTAssertLessThanOrEqual(bucket.timeIntervalSince1970, date.timeIntervalSince1970)
    }

    func testBucketStartHandlesFutureDateGracefully() {
        // If `date` is somehow in the future (clock skew), `age` clamps
        // to 0 and we use the smallest bucket size (10s). The returned
        // bucket-start should still be ≤ date.
        let now = Date(timeIntervalSince1970: 1_000_000)
        let future = Date(timeIntervalSince1970: 1_000_000 + 60)
        let bucket = HistoryDecimationPolicy.bucketStart(for: future, now: now)
        XCTAssertLessThanOrEqual(bucket.timeIntervalSince1970, future.timeIntervalSince1970)
        XCTAssertEqual(bucket.timeIntervalSince1970.truncatingRemainder(dividingBy: 10), 0)
    }
}
