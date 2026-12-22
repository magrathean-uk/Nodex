import Foundation
import Testing
@testable import NodexCore

/// History's average weights each sample by the time it covers, whatever the spacing of the stored rows.
struct HistoryAveragingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func cpuSummary(_ samples: [(age: TimeInterval, cpu: Double)], hours: Int) throws -> HistorySeriesSummary {
        let observations = samples.map {
            HistoryObservation(timestamp: now.addingTimeInterval(-$0.age), cpu: $0.cpu,
                               memory: nil, disk: nil, temperature: nil)
        }
        let key = HistoryDatasetKey(serverID: UUID(), hours: hours, revision: 0)
        let dataset = HistoryDatasetBuilder.build(observations, key: key, now: now)
        return try #require(dataset.series.first { $0.metric == .cpu }?.summary)
    }

    @Test func thinnedDaysCountAsMuchAsTheNewestDay() throws {
        // Six days at 0 % in 5 minute rows, then one day at 100 % in 30 s rows: a plain mean gives 62.5 %.
        let day: TimeInterval = 86_400
        let thinned = stride(from: 7 * day, to: day, by: -300).map { (age: $0, cpu: 0.0) }
        let recent = stride(from: day, through: 0, by: -30).map { (age: $0, cpu: 100.0) }
        let summary = try cpuSummary(thinned + recent, hours: 168)
        #expect(abs(summary.average - 100.0 / 7) < 0.1)
        #expect(summary.peak == 100)
    }

    @Test func busyMinutesWithMoreRowsDoNotDominateTheHour() throws {
        // 50 minutes at 5 % in 60 s rows, 10 minutes between 70 % and 90 % in 10 s rows: a plain mean gives 45 %.
        let steady = stride(from: 3600.0, through: 600, by: -60).map { (age: $0, cpu: 5.0) }
        let busy = (0..<60).map { (age: 590.0 - Double($0) * 10, cpu: $0.isMultiple(of: 2) ? 70.0 : 90.0) }
        let summary = try cpuSummary(steady + busy, hours: 1)
        #expect(summary.average > 17 && summary.average < 18)
        #expect(summary.peak == 90)
    }

    @Test func oneSampleIsItsOwnAverage() throws {
        #expect(try cpuSummary([(age: 60, cpu: 42)], hours: 1).average == 42)
    }
}
