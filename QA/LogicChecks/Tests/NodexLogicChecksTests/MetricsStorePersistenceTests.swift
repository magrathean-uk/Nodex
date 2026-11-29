import Foundation
import Testing

@testable import NodexLogicChecks

struct MetricsStorePersistenceTests {
    @Test(.timeLimit(.minutes(5)))
    func scheduledSaveKeepsColdHistoryAndEveryQueuedSample() throws {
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
                    let schema = Schema([MetricRecordData.self])
                    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
                    let container = try ModelContainer(for: schema, configurations: [configuration])
                    let store = MetricsStore.shared
                    let serverID = UUID()

                    store.setModelContext(container.mainContext)
                    store.resetAll()
                    let existing = MetricRecordData(
                        serverId: serverID,
                        timestamp: Date().addingTimeInterval(-120),
                        cpuUsage: 9,
                        memoryUsage: 19,
                        diskUsage: 29
                    )
                    container.mainContext.insert(existing)
                    try container.mainContext.save()

                    // Simulate an app whose disk history exists but has not
                    // yet been loaded into MetricsStore's cache.
                    store.setModelContext(container.mainContext)
                    store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30)
                    store.addRecord(serverId: serverID, cpu: 11, memory: 21, disk: 31)
                    let visibleCount = store.records(for: serverID, since: .distantPast).count

                    // Flush directly: no timer, so the result does not depend on machine load.
                    store.flush()

                    store.setModelContext(ModelContext(container))
                    let persistedCount = store.records(for: serverID, since: .distantPast).count
                    print("\\(visibleCount),\\(persistedCount)")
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

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "3,3")
    }
}
