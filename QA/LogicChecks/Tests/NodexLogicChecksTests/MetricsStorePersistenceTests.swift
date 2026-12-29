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
                let serverID = UUID(), otherID = UUID()
                let now = Date()
                var names: [UUID: String] = [:]
                let seed = ModelContext(container)
                for (name, server, cpu) in [("own", serverID, 9.0), ("other", otherID, 19.0)] {
                    let row = MetricRecordData(
                        serverId: server, timestamp: now.addingTimeInterval(-120), cpuUsage: cpu, memoryUsage: 29, diskUsage: 39)
                    names[row.id] = name
                    seed.insert(row)
                }
                try seed.save()
                store.addRecord(serverId: serverID, cpu: 10, memory: 20, disk: 30, timestamp: now)

                // `saved` is read by a context of its own, so rows that only the cache still shows do not count.
                @MainActor func state() throws -> String {
                    let shown = store.records(for: serverID, since: .distantPast).compactMap(\\.cpuUsage)
                    let saved = try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>())
                        .map { "\\(names[$0.id] ?? "unknown") \\($0.cpuUsage)" }.sorted()
                    return "shown=\\(shown) queued=\\(store.pendingRecordCount) "
                        + "latest=\\(store.latestReadings[serverID] != nil) saved=\\(saved)"
                }
                let failed = store.clearRecords(for: serverID, save: { _ in throw Boom() })
                print("cleared=\\(failed) \\(try state())")
                let cleared = store.clearRecords(for: serverID)
                print("cleared=\\(cleared) \\(try state())")
        """)
        #expect(output == [
            #"cleared=false shown=[9.0, 10.0] queued=1 latest=true saved=["other 19.0", "own 9.0"]"#,
            #"cleared=true shown=[] queued=0 latest=false saved=["other 19.0"]"#,
        ])
    }

    /// Without a database the history lives in the defaults. A clear takes out one server and keeps the rest; what
    /// cannot be decoded stays as it is, and an empty list goes with its key.
    @Test(.timeLimit(.minutes(5)))
    func aClearOfTheFallbackKeepsTheOtherServers() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Foundation
            import NodexCore

            Task { @MainActor in
                let key = "com.nodex.metrics.history", defaults = UserDefaults.standard
                let a = UUID(), b = UUID()
                func row(_ id: UUID, _ cpu: Double) -> MetricRecord {
                    MetricRecord(serverId: id, cpuUsage: cpu, memoryUsage: nil, diskUsage: nil)
                }
                func shown() -> String {
                    guard let data = defaults.data(forKey: key) else { return "no key" }
                    guard let rows = try? JSONDecoder().decode([MetricRecord].self, from: data) else {
                        return String(decoding: data, as: UTF8.self)
                    }
                    return rows.map { "\\($0.serverId == a ? "a" : "b")\\($0.cpuUsage ?? -1)" }.joined(separator: ",")
                }
                @MainActor func clear(_ label: String, _ data: Data?) {
                    if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
                    print("\\(label)=\\(MetricsStore.shared.clearRecords(for: a)) \\(shown())")
                }
                let encode = JSONEncoder().encode as ([MetricRecord]) throws -> Data
                clear("missing", nil)
                clear("undecodable", Data("no json".utf8))
                clear("empty", try? encode([]))
                clear("only-this", try? encode([row(a, 1), row(a, 2)]))
                clear("only-other", try? encode([row(b, 3)]))
                clear("both", try? encode([row(a, 1), row(b, 3), row(a, 2), row(b, 4)]))
                defaults.set(Data("no json".utf8), forKey: key)
                MetricsStore.shared.resetAll()
                print("reset=\\(shown())")
                exit(0)
            }
            dispatchMain()
            """,
            linkNodexCore: true)
        #expect(output.split(whereSeparator: \.isNewline).map(String.init) == [
            "missing=true no key", "undecodable=true no json", "empty=true no key", "only-this=true no key",
            "only-other=true b3.0", "both=true b3.0,b4.0", "reset=no key",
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
