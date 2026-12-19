import Foundation
import Testing

@testable import NodexLogicChecks

/// #45: ordered storage with explicit out-of-order handling, a revision History can key on, and an export
/// that keeps every qualifying observation.
struct HistoryDatasetStoreTests {
    @Test(.timeLimit(.minutes(5)))
    func revisionMovesOnReadingClearAndLateObservation() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import NodexCore

            Task { @MainActor in
                let store = MetricsStore.shared
                store.resetAll()
                let server = UUID()
                let other = UUID()
                let base = Date().addingTimeInterval(-3600)
                print("start", store.historyRevision(for: server))
                store.addRecord(serverId: server, cpu: 1, memory: nil, disk: nil, timestamp: base)
                store.addRecord(serverId: server, cpu: 3, memory: nil, disk: nil, timestamp: base.addingTimeInterval(120))
                let afterAppends = store.historyRevision(for: server)
                print("appends", afterAppends)
                store.addRecord(serverId: server, cpu: 2, memory: nil, disk: nil, timestamp: base.addingTimeInterval(60))
                let late = store.records(for: server, since: .distantPast).map { $0.cpuUsage ?? -1 }
                print("order", late)
                print("lateBumped", store.historyRevision(for: server) == afterAppends + 1)
                print("otherUntouched", store.historyRevision(for: other))
                let rows = store.historyObservations(for: server, since: .distantPast)
                print("rows", rows.count)
                print("csvLines", store.exportCSV(for: server, since: .distantPast).split(separator: "\\n").count)
                let before = store.historyRevision(for: server)
                store.clearRecords(for: server)
                print("clearBumped", store.historyRevision(for: server) > before)
                print("afterClear", store.records(for: server, since: .distantPast).count)
                exit(0)
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines.contains("start 0"))
        #expect(lines.contains("appends 2"))
        #expect(lines.contains("order [1.0, 2.0, 3.0]"))
        #expect(lines.contains("lateBumped true"))
        #expect(lines.contains("otherUntouched 0"))
        #expect(lines.contains("rows 3"))
        #expect(lines.contains("csvLines 4"))
        #expect(lines.contains("clearBumped true"))
        #expect(lines.contains("afterClear 0"))
    }
}
