import Foundation
import Testing
@testable import NodexCore

/// What history keeps after a day: the first sample of each 5 minute window, and its peak when it stood out.
struct HistoryRetentionPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// One hour of CPU samples 10 seconds apart that ended `daysAgo` days ago; `hot` holds the busy seconds.
    private func hour(daysAgo: Double, hot: Range<Int>, busy: Double = 100) -> [HistoryObservation] {
        let end = now.addingTimeInterval(-daysAgo * 86_400)
        return stride(from: 0, to: 3600, by: 10).map { second in
            HistoryObservation(
                timestamp: end.addingTimeInterval(Double(second - 3600)),
                cpu: hot.contains(second) ? busy : 5, memory: 40, disk: nil, temperature: nil)
        }
    }

    private func thin(_ observations: [HistoryObservation], now: Date) -> [HistoryObservation] {
        HistoryRetentionPolicy.retainedIndices(observations, now: now).map { observations[$0] }
    }

    @Test func aTwoMinutePeakSurvivesThinningAndTheAverageStaysTheSame() throws {
        let samples = hour(daysAgo: 0, hot: 1230..<1350)
        let later = now.addingTimeInterval(2 * 86_400)
        let kept = thin(samples, now: later)
        // 12 windows, the one with the peak keeps a second row.
        #expect(kept.count == 13)
        #expect(thin(kept, now: later) == kept)

        let key = HistoryDatasetKey(serverID: UUID(), hours: 168, revision: 0)
        let cpu = try #require(HistoryDatasetBuilder.build(kept, key: key, now: later).series.first { $0.metric == .cpu })
        let summary = try #require(cpu.summary)
        #expect(summary.peak == 100)
        #expect(summary.average == 5)
        let peak = try #require(cpu.plot.first { $0.value == 100 })
        #expect(peak.date == samples[123].timestamp)
    }

    @Test func aRiseTooSmallToStandOutAddsNoRow() {
        #expect(thin(hour(daysAgo: 2, hot: 1230..<1350, busy: 6), now: now).count == 12)
    }

    @Test func theNewestDayIsKeptWholeAndNothingOutlivesAWeek() {
        let recent = hour(daysAgo: 0, hot: 0..<0)
        let kept = thin(hour(daysAgo: 8, hot: 0..<0) + recent, now: now)
        #expect(kept == recent)
    }

    @Test func eachReadingKeepsItsOwnRowsAndAnUnmeasuredOneKeepsNone() {
        let start = now.addingTimeInterval(-2 * 86_400)
        func row(_ second: Double, cpu: Double? = nil, disk: Double? = nil, network: Int64? = nil) -> HistoryObservation {
            HistoryObservation(timestamp: start.addingTimeInterval(second), cpu: cpu, memory: nil, disk: disk,
                               temperature: nil, networkRx: network, networkTx: network)
        }
        let rows = [
            row(0), row(1, cpu: .nan), row(2, cpu: 10), row(3, disk: 30), row(4, cpu: 90),
            row(5, cpu: 90, disk: 31), row(6, network: 7), row(7, network: 8),
        ]
        #expect(HistoryRetentionPolicy.retainedIndices(rows, now: now) == [2, 3, 4, 6])
    }
}
