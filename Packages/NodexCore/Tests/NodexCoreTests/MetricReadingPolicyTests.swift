import Foundation
import Testing

@testable import NodexCore

struct MetricReadingPolicyTests {
    private let gib: Int64 = 1_073_741_824
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func coreOnlyPollDoesNotInventADiskObservation() {
        let readings = MetricReadingPolicy.polledReadings(
            now: now, cpu: 12, memoryUsed: 4 * gib, memoryTotal: 8 * gib,
            freshDisk: nil, freshTemperature: nil)
        #expect(readings.disk == nil)
        #expect(readings.diskObservedAt == nil)
        #expect(readings.unavailable.contains(.disk))
        #expect(readings.memory == 50)
        #expect(readings.temperature == nil)
    }

    @Test func capacityPollRecordsDiskWithItsObservationTime() {
        let readings = MetricReadingPolicy.polledReadings(
            now: now, cpu: 3, memoryUsed: gib, memoryTotal: 8 * gib,
            freshDisk: 47, freshTemperature: 0)
        #expect(readings.disk == 47)
        #expect(readings.diskObservedAt == now)
        #expect(readings.temperature == 0)
        #expect(readings.temperatureObservedAt == now)
        #expect(readings.unavailable.isEmpty)
    }

    @Test func genuineZeroDiffersFromMissing() {
        let zero = MetricReadingPolicy.polledReadings(
            now: now, cpu: 0, memoryUsed: 0, memoryTotal: 8 * gib,
            freshDisk: 0, freshTemperature: nil)
        #expect(zero.cpu == 0 && zero.memory == 0 && zero.disk == 0)
        #expect(zero.unavailable.isEmpty)
        let missing = MetricReadingPolicy.polledReadings(
            now: now, cpu: nil, memoryUsed: 0, memoryTotal: 0,
            freshDisk: nil, freshTemperature: nil)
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

    @Test func aCPUWithoutAReadingIsUnavailableNotZero() {
        #expect(MetricReadingPolicy.cpu(percent: nil, isWaiting: true) == .waiting)
        #expect(MetricReadingPolicy.cpu(percent: nil, isWaiting: false) == .unavailable)
    }

    @Test func cachedDiskKeepsItsAge() {
        let observed = now.addingTimeInterval(-600)
        #expect(MetricReadingPolicy.rootDisk(percent: 47, observedAt: now.addingTimeInterval(-30), now: now) == .value(47))
        #expect(MetricReadingPolicy.rootDisk(percent: 47, observedAt: observed, now: now)
            == .stale(47, observedAt: observed))
        #expect(MetricReadingPolicy.rootDisk(percent: nil, observedAt: nil, now: now) == .waiting)
        #expect(MetricReadingPolicy.rootDisk(percent: nil, observedAt: now, now: now) == .unavailable)
    }

    @Test func slowReadingsShareOneAgeLimit() {
        #expect(!MetricReadingPolicy.isStale(observedAt: nil, now: now))
        #expect(!MetricReadingPolicy.isStale(observedAt: now.addingTimeInterval(-300), now: now))
        #expect(MetricReadingPolicy.isStale(observedAt: now.addingTimeInterval(-301), now: now))
    }

    /// CPU, memory and swap turn old with the title, after three poll intervals.
    @Test func coreReadingsAgeWithThePollInterval() {
        func aged(_ reading: ReadingDisplay, _ age: TimeInterval) -> ReadingDisplay {
            MetricReadingPolicy.aged(reading, observedAt: now.addingTimeInterval(-age), now: now, pollInterval: 10)
        }
        #expect(aged(.value(12), 30) == .value(12))
        #expect(aged(.value(12), 31) == .stale(12, observedAt: now.addingTimeInterval(-31)))
        #expect(aged(.waiting, 3_600) == .waiting)
        #expect(aged(.absent, 3_600) == .absent)
        #expect(MetricReadingPolicy.aged(.value(12), observedAt: nil, now: now, pollInterval: 10) == .value(12))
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

    /// Ten minutes in the background are a gap in the live trend, a missed poll is not.
    @Test func theLiveTrendBreaksWhereNothingWasMeasured() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [0, 10, 30, 630, 640].map { ChartSample(date: t0.addingTimeInterval($0), value: 20) }
        let points = ChartSeriesPolicy.plot(samples, maxGap: ChartGapPolicy.liveMaxGap(pollInterval: 10))
        #expect(points.map(\.segment) == [0, 0, 0, 1, 1])
        #expect(ChartGapPolicy.liveMaxGap(pollInterval: 2) == 60)
        #expect(ChartGapPolicy.liveMaxGap(pollInterval: 120) == 360)
    }
}
