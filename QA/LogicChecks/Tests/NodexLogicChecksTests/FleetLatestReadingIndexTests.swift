import Foundation
import Testing

@testable import NodexLogicChecks

/// #41: a cold fleet summary reads one row per field, never the retained history, and clearing a server drops its entry.
struct FleetLatestReadingIndexTests {
    @Test(.timeLimit(.minutes(5)))
    func coldIndexNeedsNoHistoryAndClearingInvalidates() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let store = MetricsStore.shared
                    let serverID = UUID()
                    let emptyID = UUID()
                    store.setModelContext(container.mainContext)
                    store.resetAll()
                    let base = Date().addingTimeInterval(-300)
                    store.addRecord(serverId: serverID, cpu: 10, memory: 50, disk: 91,
                        diskObservedAt: base, timestamp: base)
                    store.addRecord(serverId: serverID, cpu: nil, memory: 52, disk: nil,
                        networkRx: nil, networkTx: nil, timestamp: base.addingTimeInterval(60))
                    store.flush()
                    store.setModelContext(ModelContext(container))
                    var historyReads = 0
                    store.fetchRows = { context, descriptor in
                        historyReads += 1
                        return try context.fetch(descriptor)
                    }
                    print("beforeLoad", store.latestReadings[serverID] == nil)

                    store.loadLatestReadings(for: [serverID, emptyID, serverID])
                    print("coldHistoryReads", historyReads)
                    let latest = store.latestReadings[serverID]
                    print("cpu", latest?.cpu?.value as Any)
                    print("memory", latest?.memory?.value as Any)
                    print("disk", latest?.disk?.value as Any)
                    print("lastSample", latest?.lastSampleAt == base.addingTimeInterval(60))
                    print("neverObserved", store.latestReadings[emptyID] == nil || store.latestReadings[emptyID]?.lastSampleAt == nil)

                    store.loadLatestReadings(for: [serverID, emptyID])
                    print("secondLoad", store.latestReadings[serverID] == latest, historyReads)
                    // The counter sees a read of the history when there is one.
                    print("history", store.records(for: serverID, since: base).count, historyReads)

                    store.clearRecords(for: serverID)
                    print("afterClear", store.latestReadings[serverID] == nil)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines.contains("beforeLoad true"))
        #expect(lines.contains("cpu Optional(10.0)"))
        #expect(lines.contains("memory Optional(52.0)"))
        #expect(lines.contains("disk Optional(91.0)"))
        #expect(lines.contains("lastSample true"))
        #expect(lines.contains("neverObserved true"))
        #expect(lines.contains("coldHistoryReads 0"), "\(lines)")
        #expect(lines.contains("secondLoad true 0"), "\(lines)")
        #expect(lines.contains("history 2 1"), "\(lines)")
        #expect(lines.contains("afterClear true"))
    }
}
