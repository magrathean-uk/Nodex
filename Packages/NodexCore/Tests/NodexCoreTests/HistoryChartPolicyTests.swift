import Foundation
import Testing
@testable import NodexCore

struct HistoryChartPolicyTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func series(_ values: [Double], step: TimeInterval = 10) -> [ChartSample] {
        values.enumerated().map { ChartSample(date: t0.addingTimeInterval(Double($0.offset) * step), value: $0.element) }
    }

    @Test func lonePeakAtIndex180Of361Survives() {
        var values = Array(repeating: 10.0, count: 361)
        values[180] = 97
        let plot = ChartSeriesPolicy.plot(series(values))
        #expect(plot.contains { $0.value == 97 })
        #expect(plot.count <= 361)
        #expect(plot.first?.date == t0)
        #expect(plot.last?.date == t0.addingTimeInterval(3600))
    }

    @Test func flatDataStaysWithinObservedRangeAndInOrder() {
        let plot = ChartSeriesPolicy.plot(series(Array(repeating: 42, count: 1000)))
        #expect(plot.allSatisfy { $0.value == 42 })
        #expect(zip(plot, plot.dropFirst()).allSatisfy { $0.date < $1.date })
        #expect(plot.count <= 362)
    }

    @Test func gapSplitsSegmentsAndSingleObservationIsIsolated() {
        let samples = series([1, 2]) + [ChartSample(date: t0.addingTimeInterval(7200), value: 5)]
        let plot = ChartSeriesPolicy.plot(samples)
        #expect(plot.map(\.segment) == [0, 0, 1])
        #expect(plot.map(\.isIsolated) == [false, false, true])
    }

    @Test func retentionKeepsElapsedTimeNotSampleCount() {
        let samples = series([1, 2, 3, 4], step: 600)
        let now = t0.addingTimeInterval(1800)
        let kept = ChartSeriesPolicy.retained(samples, now: now, window: 1000, maxCount: 100)
        #expect(kept.count == 2)
        // Samples dated after `now` were taken before the clock was set back.
        let earlier = ChartSeriesPolicy.retained(
            samples, now: t0.addingTimeInterval(700), window: 1000, maxCount: 100)
        #expect(earlier.map(\.value) == [1, 2])
    }

    @Test func summaryAndLabels() throws {
        let summary = try #require(HistorySeriesSummary(series([10, 30, 20])))
        #expect(summary.average == 22.5 && summary.peak == 30 && summary.latest.value == 20)
        #expect(summary.isOlder(than: t0.addingTimeInterval(7200)))
        #expect(HistoryPeriodPolicy.shortLabel(hours: 168) == "7d")
        #expect(HistoryPeriodPolicy.shortLabel(hours: 24) == "24h")
        #expect(HistoryPeriodPolicy.shortLabel(hours: 1) == "1h")
        let unread = HistoryPeriodPolicy.unreadableExplanation(serverName: "demo")
        #expect(unread.contains("demo") && unread.contains("could not be read"))
        #expect(!unread.contains("No readings"))
        let text = HistoryPeriodPolicy.emptyExplanation(serverName: "demo", hours: 168, isRecording: false)
        #expect(text.contains("demo") && text.contains("7 days") && text.contains("Recording is off"))
        #expect(HistorySeriesSummary([]) == nil)
    }

    @Test func axisDensityAdapts() {
        #expect(ChartTimeAxisPolicy.tickCount(width: 200, includesDate: true) < ChartTimeAxisPolicy.tickCount(width: 700, includesDate: false))
        #expect(ChartTimeAxisPolicy.includesDate(start: t0, end: t0.addingTimeInterval(7 * 86400)))
    }
}
