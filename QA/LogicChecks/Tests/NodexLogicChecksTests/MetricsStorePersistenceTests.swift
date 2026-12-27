import Foundation
import Testing

@testable import NodexLogicChecks

struct MetricsStorePersistenceTests {
    @Test(.timeLimit(.minutes(5)))
    func flushKeepsColdHistoryAndEveryQueuedSample() throws {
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

    /// The app only saves through the timer, so it must fire, and again for samples that come after a save.
    @Test(.timeLimit(.minutes(5)))
    func theTimerSavesQueuedSamplesMoreThanOnce() throws {
        let output = try Self.run("""
                store.saveDelay = .milliseconds(20)
                @MainActor func waitForSave() async throws {
                    let deadline = Date().addingTimeInterval(30)
                    while store.pendingRecordCount > 0, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
                }
                let serverID = UUID()
                store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30)
                store.addRecord(serverId: serverID, cpu: 11, memory: 21, disk: 31)
                print("queued=\\(store.pendingRecordCount)")
                try await waitForSave()
                store.addRecord(serverId: serverID, cpu: 12, memory: 22, disk: 32)
                try await waitForSave()
                let rows = try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>())
                print("saved=\\(rows.map(\\.cpuUsage).sorted()) queued=\\(store.pendingRecordCount)")
        """)
        #expect(output == ["queued=2", "saved=[10.0, 11.0, 12.0] queued=0"])
    }

    @Test(.timeLimit(.minutes(5)))
    func aFailedReadDoesNotPassTheNewestSamplesOffAsTheWholeHistory() throws {
        let output = try Self.run("""
                let serverID = UUID()
                let now = Date()
                let seed = ModelContext(container)
                seed.insert(MetricRecordData(
                    serverId: serverID, timestamp: now.addingTimeInterval(-120), cpuUsage: 9, memoryUsage: 19, diskUsage: 29))
                try seed.save()

                var failures = 1
                store.fetchRows = { context, descriptor in
                    if failures > 0 { failures -= 1; throw Boom() }
                    return try context.fetch(descriptor)
                }
                store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30, timestamp: now.addingTimeInterval(-60))
                print("failures=\\(failures) queued=\\(store.pendingRecordCount)")
                store.addRecord(serverId: serverID, cpu: 11, memory: 21, disk: 31, timestamp: now)
                print("history=\\(store.records(for: serverID, since: .distantPast).compactMap(\\.cpuUsage))")
                store.flush()
                store.setModelContext(ModelContext(container))
                print("stored=\\(store.records(for: serverID, since: .distantPast).compactMap(\\.cpuUsage))")
        """)
        #expect(output == ["failures=0 queued=1", "history=[9.0, 10.0, 11.0]", "stored=[9.0, 10.0, 11.0]"])
    }

    /// #142: History and its export must tell a store that does not answer from a period without readings.
    @Test(.timeLimit(.minutes(5)))
    func aFailedReadIsNotAnEmptyPeriod() throws {
        let output = try Self.run("""
                let serverID = UUID(), quiet = UUID()
                let now = Date()
                let seed = ModelContext(container)
                seed.insert(MetricRecordData(
                    serverId: serverID, timestamp: now.addingTimeInterval(-120), cpuUsage: 9, memoryUsage: 19, diskUsage: 29))
                try seed.save()

                var isFailing = true
                store.fetchRows = { context, descriptor in
                    if isFailing { throw Boom() }
                    return try context.fetch(descriptor)
                }
                @MainActor func read(_ id: UUID) -> String {
                    store.historyObservations(for: id, since: .distantPast).map { "\\($0.compactMap(\\.cpu))" } ?? "unread"
                }
                print("cold=\\(read(serverID)) again=\\(read(serverID)) quiet=\\(read(quiet))")
                store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30, timestamp: now)
                print("with-a-queued-sample=\\(read(serverID)) queued=\\(store.pendingRecordCount)")
                isFailing = false
                print("recovered=\\(read(serverID)) quiet=\\(read(quiet))")
                store.flush()
                let rows = try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>())
                print("stored=\\(rows.map(\\.cpuUsage).sorted()) queued=\\(store.pendingRecordCount)")
        """)
        #expect(output == [
            "cold=unread again=unread quiet=unread", "with-a-queued-sample=unread queued=1",
            "recovered=[9.0, 10.0] quiet=[]", "stored=[9.0, 10.0] queued=0",
        ])
        // The screen cannot be built here: both readers of the history have to handle the failed read.
        let view = try SourceHarness.text("Nodex/UI/Screens/History/HistoryView.swift")
        #expect(view.contains("if unreadable == currentRequest {"))
        #expect(view.contains("for: request.serverID, since: since) else {\n            exportState = .failed("))
    }

    @Test(.timeLimit(.minutes(5)))
    func aFailedClearSaysSoAndDropsNothing() throws {
        let output = try Self.run("""
                let serverID = UUID()
                store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30)
                @MainActor func state() -> String {
                    let shown = store.records(for: serverID, since: .distantPast).count
                    return "shown=\\(shown) queued=\\(store.pendingRecordCount) latest=\\(store.latestReadings[serverID] != nil)"
                }
                let failed = store.clearRecords(for: serverID, save: { _ in throw Boom() })
                print("cleared=\\(failed) \\(state())")
                let cleared = store.clearRecords(for: serverID)
                print("cleared=\\(cleared) \\(state())")
        """)
        #expect(output == [
            "cleared=false shown=1 queued=1 latest=true",
            "cleared=true shown=0 queued=0 latest=false",
        ])
    }

    /// Runs `body` with `store`, the real MetricsStore, on an empty in-memory `container`.
    private static func run(_ body: String) throws -> [String] {
        try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let store = MetricsStore.shared
                    store.setModelContext(container.mainContext)
            \(body)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true
        ).split(whereSeparator: \.isNewline).map(String.init)
    }
}
