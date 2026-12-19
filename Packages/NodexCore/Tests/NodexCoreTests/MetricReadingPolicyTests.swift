import Foundation
import Testing

@testable import NodexCore

struct MetricReadingPolicyTests {
    private let gib: Int64 = 1_073_741_824
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func coreOnlyPollDoesNotInventADiskObservation() {
        let readings = MetricReadingPolicy.polledReadings(
            now: now, cpu: 12, memoryUsed: 4 * gib, memoryTotal: 8 * gib,
            freshRoot: nil, freshTemperature: nil)
        #expect(readings.disk == nil)
        #expect(readings.diskObservedAt == nil)
        #expect(readings.unavailable.contains(.disk))
        #expect(readings.memory == 50)
        #expect(readings.temperature == nil)
    }

    @Test func capacityPollRecordsDiskWithItsObservationTime() {
        let readings = MetricReadingPolicy.polledReadings(
            now: now, cpu: 3, memoryUsed: gib, memoryTotal: 8 * gib,
            freshRoot: (120 * gib, 256 * gib), freshTemperature: 0)
        #expect(abs((readings.disk ?? 0) - 46.875) < 0.001)
        #expect(readings.diskObservedAt == now)
        #expect(readings.temperature == 0)
        #expect(readings.temperatureObservedAt == now)
        #expect(readings.unavailable.isEmpty)
    }

    @Test func genuineZeroDiffersFromMissing() {
        let zero = MetricReadingPolicy.polledReadings(
            now: now, cpu: 0, memoryUsed: 0, memoryTotal: 8 * gib,
            freshRoot: (0, gib), freshTemperature: nil)
        #expect(zero.cpu == 0 && zero.memory == 0 && zero.disk == 0)
        #expect(zero.unavailable.isEmpty)
        let missing = MetricReadingPolicy.polledReadings(
            now: now, cpu: nil, memoryUsed: 0, memoryTotal: 0,
            freshRoot: (0, 0), freshTemperature: nil)
        #expect(missing.cpu == nil && missing.memory == nil && missing.disk == nil)
        #expect(missing.unavailable == [.cpu, .memory, .disk])
    }

    @Test func displayStatesAreDistinct() {
        #expect(MetricReadingPolicy.cpu(percent: 0, isWaiting: true) == .waiting)
        #expect(MetricReadingPolicy.cpu(percent: 0, isWaiting: false) == .value(0))
        #expect(MetricReadingPolicy.cpu(percent: .nan, isWaiting: false) == .unavailable)
        #expect(MetricReadingPolicy.memory(used: 0, total: 0) == .waiting)
        #expect(MetricReadingPolicy.swap(used: 0, total: 0, memoryMeasured: false) == .waiting)
        #expect(MetricReadingPolicy.swap(used: 0, total: 0, memoryMeasured: true) == .absent)
        #expect(MetricReadingPolicy.swap(used: 0, total: gib, memoryMeasured: true) == .value(0))
    }

    @Test func cachedDiskKeepsItsAgeAndAbout47Percent() {
        let observed = now.addingTimeInterval(-600)
        let fresh = MetricReadingPolicy.rootDisk(
            used: 120 * gib, total: 256 * gib, observedAt: now.addingTimeInterval(-30), now: now)
        let stale = MetricReadingPolicy.rootDisk(
            used: 120 * gib, total: 256 * gib, observedAt: observed, now: now)
        guard case .value(let freshValue) = fresh, case .stale(let staleValue, let at) = stale else {
            Issue.record("unexpected states \(fresh) \(stale)")
            return
        }
        #expect(abs(freshValue - 47) < 0.2 && abs(staleValue - 47) < 0.2)
        #expect(at == observed)
        #expect(MetricReadingPolicy.rootDisk(used: 0, total: 0, observedAt: nil, now: now) == .waiting)
    }

    @Test func fleetMeanIgnoresMissingValues() {
        #expect(MetricReadingPolicy.mean([nil, nil]) == nil)
        #expect(MetricReadingPolicy.mean([nil, 40, 60]) == 50)
        #expect(MetricReadingPolicy.mean([0, 40]) == 20)
    }
}

struct ChartGapPolicyTests {
    @Test func gapsStartANewSegmentAndLaterReadingsResumeTheSeries() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = [0, 60, 120, 3_600, 3_660].map { t0.addingTimeInterval(TimeInterval($0)) }
        #expect(ChartGapPolicy.segments(for: dates) == [0, 0, 0, 1, 1])
        #expect(ChartGapPolicy.segments(for: []) == [])
    }
}
