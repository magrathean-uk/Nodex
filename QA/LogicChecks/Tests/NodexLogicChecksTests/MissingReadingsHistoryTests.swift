import Foundation
import Testing

@testable import NodexLogicChecks

/// #32: a missing reading is a gap in the stored rows, the latest-value lookup and the CSV, never a zero.
struct MissingReadingsHistoryTests {
    @Test(.timeLimit(.minutes(5)))
    func gapsSurviveStorageCSVAndFleetLookup() throws {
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
            import SwiftData

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let store = MetricsStore.shared
                    let serverID = UUID()
                    store.setModelContext(container.mainContext)
                    store.resetAll()
                    let base = Date().addingTimeInterval(-600)

                    // Older row written before availability existed: its zero stays a reading.
                    container.mainContext.insert(MetricRecordData(
                        serverId: serverID, timestamp: base.addingTimeInterval(-60),
                        cpuUsage: 0, memoryUsage: 0, diskUsage: 0))
                    try container.mainContext.save()
                    store.setModelContext(container.mainContext)

                    // Disk observed once, then a core-only sample with no disk and a waiting CPU.
                    store.addRecord(serverId: serverID, cpu: 10, memory: 50, disk: 46.9,
                        diskObservedAt: base, timestamp: base)
                    store.addRecord(serverId: serverID, cpu: nil, memory: 51, disk: nil,
                        networkRx: nil, networkTx: nil, timestamp: base.addingTimeInterval(60))
                    store.flush()
                    store.setModelContext(ModelContext(container))

                    let rows = store.records(for: serverID, since: .distantPast)
                    let legacy = rows[0]
                    let core = rows[2]
                    print("legacy", legacy.cpuUsage as Any, legacy.diskUsage as Any)
                    print("core", core.cpuUsage as Any, core.diskUsage as Any, core.networkRxBytes as Any)
                    print("observed", rows[1].diskObservedAt == base)
                    store.loadLatestReadings(for: [serverID])
                    print("latestDisk", store.latestReadings[serverID]?.disk?.value as Any)
                    let csv = HistoryCSVFormatter.render(store.historyObservations(for: serverID, since: .distantPast) ?? [])
                    print(csv.split(separator: "\\n").last!.split(separator: ",", omittingEmptySubsequences: false).dropFirst().joined(separator: "|"))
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
        #expect(lines.contains("legacy Optional(0.0) Optional(0.0)"))
        #expect(lines.contains("core nil nil nil"))
        #expect(lines.contains("observed true"))
        #expect(lines.contains("latestDisk Optional(46.9)"))
        #expect(lines.last == "|51.0||||")
    }
}
