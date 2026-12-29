import Foundation
import Testing
@testable import NodexCore

struct HistoryDatasetPolicyTests {
    private let server = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func observations(_ count: Int, cpu: Double? = 10) -> [HistoryObservation] {
        (0..<count).map { index in
            HistoryObservation(timestamp: now.addingTimeInterval(Double(index - count) * 30),
                               cpu: cpu.map { $0 + Double(index % 7) }, memory: nil, disk: 40, temperature: nil,
                               networkRx: 5, networkTx: nil)
        }
    }

    @Test func buildsReducedSeriesAndFullSummaries() {
        let key = HistoryDatasetKey(serverID: server, hours: 24, revision: 3)
        let dataset = HistoryDatasetBuilder.build(observations(2000), key: key, now: now)
        #expect(dataset.count == 2000)
        let cpu = dataset.series.first { $0.metric == .cpu }
        #expect((cpu?.plot.count ?? 0) <= 400)
        #expect(cpu?.summary?.count == 2000)
        #expect(dataset.populated.map(\.metric) == [.cpu, .disk])
        #expect(dataset.periodEnd == now)
    }

    @Test func keyMatchesOnlyItsServerAndRange() {
        let key = HistoryDatasetKey(serverID: server, hours: 24, revision: 1)
        #expect(key.isFor(serverID: server, hours: 24))
        #expect(!key.isFor(serverID: server, hours: 1))
        #expect(!key.isFor(serverID: UUID(), hours: 24))
        #expect(key != HistoryDatasetKey(serverID: server, hours: 24, revision: 2))
    }

    @Test func orderedAppendNeedsNoSortAndLateObservationIsPlaced() {
        var items = [1, 2, 4].map { Date(timeIntervalSince1970: Double($0)) }
        #expect(HistoryOrdering.insert(Date(timeIntervalSince1970: 5), into: &items, by: { $0 }))
        #expect(!HistoryOrdering.insert(Date(timeIntervalSince1970: 3), into: &items, by: { $0 }))
        #expect(items.map(\.timeIntervalSince1970) == [1, 2, 3, 4, 5])
        #expect(HistoryOrdering.isOrdered(items, by: { $0 }))
    }

    @Test func exportKeepsEveryObservationAndBlankMissingCells() throws {
        let rows = observations(2000, cpu: nil)
        let csv = HistoryCSVFormatter.render(rows)
        let lines = csv.split(separator: "\n")
        try #require(lines.count == 2001)
        #expect(lines[1].contains(",,,40.0,,5,"))
        #expect(csv.hasSuffix("\n"))
    }
}
