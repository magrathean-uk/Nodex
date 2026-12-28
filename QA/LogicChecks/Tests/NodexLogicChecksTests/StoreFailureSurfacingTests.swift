import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #26 items 15, 16, 34 and the 7-day half of 31 (lane I8, D52, D54, D66).
struct StoreFailureSurfacingTests {
    private static let modelSources = [
        "Nodex/Models/Models.swift",
        "Nodex/Models/Data/PersistentModels.swift",
        "Nodex/Models/Data/MetricRecordData.swift",
        "Nodex/Models/Stores/MetricsStore.swift",
        "Nodex/Core/Utils/Logging.swift",
    ]

    private static func stripped(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(
            try SourceHarness.text(path)
        )
    }

    // MARK: - Item 31 (retention, D66), real MetricsStore in memory and from disk

    @Test(.timeLimit(.minutes(5)))
    func retentionKeepsDayAtFullRateThenFiveMinuteSamplesToSevenDays() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            func near(_ r: MetricRecord, _ date: Date) -> Bool { abs(r.timestamp.timeIntervalSince(date)) < 1 }

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let context = container.mainContext
                    let store = MetricsStore.shared
                    store.setModelContext(context)
                    store.resetAll()

                    let now = Date()
                    let day: TimeInterval = 86_400
                    // Two samples in one 5 minute window three days back, one at six days, one at eight.
                    let threeDays = floor(now.addingTimeInterval(-3 * day).timeIntervalSince1970 / 300) * 300
                    var samples: [(Date, Double)] = [
                        (now.addingTimeInterval(-8 * day), 8),
                        (now.addingTimeInterval(-6 * day), 6),
                        (Date(timeIntervalSince1970: threeDays + 10), 31),
                        (Date(timeIntervalSince1970: threeDays + 70), 32),
                    ]
                    // 2880 samples at 30 s: the newest 24 hours.
                    for i in 0..<2880 { samples.append((now.addingTimeInterval(-Double(2879 - i) * 30), 1)) }

                    // In memory: through addRecord.
                    let liveServer = UUID()
                    for (date, cpu) in samples {
                        store.addRecord(MetricRecord(serverId: liveServer, timestamp: date, cpuUsage: cpu, memoryUsage: 0, diskUsage: 0))
                    }
                    let live = store.records(for: liveServer, since: .distantPast)

                    // From disk: the same samples as rows, read back cold.
                    let diskServer = UUID()
                    for (date, cpu) in samples {
                        context.insert(MetricRecordData(serverId: diskServer, timestamp: date, cpuUsage: cpu, memoryUsage: 0, diskUsage: 0))
                    }
                    try context.save()
                    store.setModelContext(context)
                    let disk = store.records(for: diskServer, since: .distantPast)

                    func summary(_ rows: [MetricRecord]) -> String {
                        let sixDays = rows.contains { near($0, now.addingTimeInterval(-6 * day)) }
                        let eightDays = rows.contains { near($0, now.addingTimeInterval(-8 * day)) }
                        let bucket = rows.filter { $0.cpuUsage == 31 || $0.cpuUsage == 32 }.count
                        return "\\(rows.count)/6d=\\(sixDays)/8d=\\(eightDays)/bucket=\\(bucket)"
                    }
                    print("live=\\(summary(live)) disk=\\(summary(disk))")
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

        // 2880 recent + the six day sample + one of the two same-window samples; the eight day sample is gone.
        let expected = "2882/6d=true/8d=false/bucket=1"
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "live=\(expected) disk=\(expected)")
    }

    @Test(.timeLimit(.minutes(5)))
    func retentionCapsAWeekOfThirtySecondSamples() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources,
            program: """
            import Foundation

            let now = Date()
            let serverID = UUID()
            var records: [MetricRecord] = []
            // Eight days at 30 s, oldest first.
            for i in 0..<(8 * 2880) {
                let age = Double(8 * 2880 - 1 - i) * 30
                records.append(MetricRecord(serverId: serverID, timestamp: now.addingTimeInterval(-age), cpuUsage: 1, memoryUsage: 0, diskUsage: 0))
            }
            let kept = MetricsRetention.apply(records, now: now)
            let again = MetricsRetention.apply(kept, now: now)
            let tooOld = kept.filter { now.timeIntervalSince($0.timestamp) > 7 * 86_400 }.count
            let recent = kept.filter { now.timeIntervalSince($0.timestamp) <= 86_400 }.count
            print("\\(kept.count < 2880 + 1730 + 2),\\(kept.count > 2880 + 1700),\\(kept.map(\\.id) == again.map(\\.id)),\\(tooOld),\\(recent)")
            """,
            linkNodexCore: true
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "true,true,true,0,2881")
    }

    // MARK: - Items 15, 16, 34: the shared helper and the migration, real code

    @Test(.timeLimit(.minutes(5)))
    func failedSavesRollBackSurfaceAndNeverDuplicate() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources + ["Nodex/Models/Data/DataMigration.swift"],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            // A context is only valid while its container lives.
            @MainActor var containers: [ModelContainer] = []

            @MainActor func newContext() throws -> ModelContext {
                let container = try ModelContainer(
                    for: Schema([SSHKeyRecord.self, MetricRecordData.self, ServerConfigRecord.self]),
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                containers.append(container)
                return container.mainContext
            }

            Task { @MainActor in
                do {
                    var lines: [String] = []

                    // Item 15: a failed row delete keeps the row and never runs the Keychain step.
                    let context = try newContext()
                    let row = SSHKeyRecord(name: "k", fingerprint: "SHA256:x", keychainID: "kc", keyType: "ed25519")
                    context.insert(row)
                    try context.save()
                    var cleared = false
                    var threw = false
                    do {
                        try StorePersistence.deleteRow(row, in: context, save: { _ in throw Boom() }, afterSave: { cleared = true })
                    } catch { threw = true }
                    let survivors = try context.fetch(FetchDescriptor<SSHKeyRecord>()).count
                    lines.append("failedDelete threw=\\(threw) cleared=\\(cleared) rows=\\(survivors) dirty=\\(context.hasChanges)")

                    var order: [String] = []
                    try StorePersistence.deleteRow(row, in: context, save: { try $0.save(); order.append("save") }, afterSave: { order.append("clear") })
                    let remaining = try context.fetch(FetchDescriptor<SSHKeyRecord>()).count
                    lines.append("delete order=\\(order.joined(separator: ">")) rows=\\(remaining)")

                    // Item 15: commit() rolls back and says so.
                    let ok = StorePersistence.commit(context, "test", changes: { scratch in
                        scratch.insert(SSHKeyRecord(name: "n", fingerprint: "f", keychainID: "k2", keyType: "rsa"))
                    }, save: { _ in throw Boom() })
                    lines.append("commit ok=\\(ok) inserted=\\(context.insertedModelsArray.count)")

                    // Item 34: attempt() reports a failure and stays quiet on success.
                    let failure = StorePersistence.attempt("remove the saved host key") { throw Boom() }
                    let success = StorePersistence.attempt("remove the saved host key") {}
                    lines.append("attempt failure=\\(failure != nil) success=\\(success == nil)")

                    // Item 16: a failed migration save leaves nothing behind and a retry is exact.
                    let defaults = UserDefaults(suiteName: "nodex-i8-\\(UUID().uuidString)")!
                    let serverID = UUID()
                    let server = HostConfig(id: serverID, displayName: "s", hostname: "h", port: 22, username: "u", pollIntervalSeconds: 30, alertLookbackMinutes: 5)
                    let metrics = (0..<3).map { MetricRecord(serverId: serverID, timestamp: Date().addingTimeInterval(Double($0) * -30), cpuUsage: 1, memoryUsage: 2, diskUsage: 3) }
                    defaults.set(try JSONEncoder().encode([server]), forKey: "com.nodex.servers")
                    defaults.set(try JSONEncoder().encode(metrics), forKey: "com.nodex.metrics.history")

                    let migration = try newContext()
                    DataMigration.migrateIfNeeded(context: migration, defaults: defaults, save: { _ in throw Boom() })
                    let leftover = migration.insertedModelsArray.count
                    let keysKept = defaults.data(forKey: "com.nodex.servers") != nil && defaults.data(forKey: "com.nodex.metrics.history") != nil
                    lines.append("failedMigration leftover=\\(leftover) keysKept=\\(keysKept) marked=\\(defaults.bool(forKey: "com.nodex.swiftdata.migrated.v1"))")

                    DataMigration.migrateIfNeeded(context: migration, defaults: defaults)
                    let metricRows = try migration.fetch(FetchDescriptor<MetricRecordData>()).count
                    let serverRows = try migration.fetch(FetchDescriptor<ServerConfigRecord>()).count
                    lines.append("retry metrics=\\(metricRows) servers=\\(serverRows) keysGone=\\(defaults.data(forKey: "com.nodex.servers") == nil) marked=\\(defaults.bool(forKey: "com.nodex.swiftdata.migrated.v1"))")

                    // Item 16: rows that already reached disk are not inserted a second time.
                    let partial = try newContext()
                    for metric in metrics { partial.insert(MetricRecordData(from: metric)) }
                    partial.insert(ServerConfigRecord(from: server))
                    try partial.save()
                    defaults.set(false, forKey: "com.nodex.swiftdata.migrated.v1")
                    defaults.set(try JSONEncoder().encode([server]), forKey: "com.nodex.servers")
                    defaults.set(try JSONEncoder().encode(metrics), forKey: "com.nodex.metrics.history")
                    DataMigration.migrateIfNeeded(context: partial, defaults: defaults)
                    let metricRows2 = try partial.fetch(FetchDescriptor<MetricRecordData>()).count
                    let serverRows2 = try partial.fetch(FetchDescriptor<ServerConfigRecord>()).count
                    lines.append("partial metrics=\\(metricRows2) servers=\\(serverRows2)")

                    print(lines.joined(separator: "\\n"))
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

        let expected = [
            "failedDelete threw=true cleared=false rows=1 dirty=false",
            "delete order=save>clear rows=0",
            "commit ok=false inserted=0",
            "attempt failure=true success=true",
            "failedMigration leftover=0 keysKept=true marked=false",
            "retry metrics=3 servers=1 keysGone=true marked=true",
            "partial metrics=3 servers=1",
        ].joined(separator: "\n")
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
    }

    /// Item 16 on a store that already holds a part of the old data and rows of its own. The servers are saved, the
    /// metrics are not, and the next launch does the rest. The old data also repeats an ID.
    @Test(.timeLimit(.minutes(5)))
    func aRetryCompletesAPartlyFilledStoreWithoutDuplicates() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources + [
                "Nodex/Models/Data/DataContainer.swift", "Nodex/Models/Data/DataMigration.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}
            let serversKey = "com.nodex.servers", metricsKey = "com.nodex.metrics.history"
            let markerKey = "com.nodex.swiftdata.migrated.v1"

            func server(_ host: String, _ name: String, port: Int, id: UUID = UUID()) -> HostConfig {
                HostConfig(
                    id: id, displayName: name, groupName: "Lab", tags: ["a", "b"], hostname: host, port: port,
                    username: "u", authMethod: .password(keychainID: "kc-" + name), pollIntervalSeconds: 30,
                    alertLookbackMinutes: 5)
            }
            func metric(
                _ second: TimeInterval, _ serverID: UUID, cpu: Double?, memory: Double?, id: UUID = UUID()
            ) -> MetricRecord {
                let time = Date(timeIntervalSinceReferenceDate: 800_000_000 + second)
                return MetricRecord(
                    id: id, serverId: serverID, timestamp: time, cpuUsage: cpu, memoryUsage: memory, diskUsage: 3,
                    cpuTemperature: 41, networkRxBytes: 5, networkTxBytes: 6,
                    diskObservedAt: time.addingTimeInterval(-10), temperatureObservedAt: time.addingTimeInterval(-20))
            }
            func text(_ row: MetricRecord) -> String {
                let time = row.timestamp.timeIntervalSinceReferenceDate
                let values: [Any?] = [
                    row.cpuUsage, row.memoryUsage, row.diskUsage, row.cpuTemperature, row.networkRxBytes,
                    row.networkTxBytes, row.diskObservedAt?.timeIntervalSinceReferenceDate,
                    row.temperatureObservedAt?.timeIntervalSinceReferenceDate,
                ]
                let read = values.map { value in value.map { "\\($0)" } ?? "nil" }.joined(separator: "/")
                return "\\(time) \\(row.id) \\(row.serverId) \\(read)"
            }

            Task { @MainActor in
                do {
                    let directory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("nodex-partial-\\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let store = directory.appendingPathComponent("Nodex.store")
                    let suite = "nodex-partial-\\(UUID().uuidString)"
                    let defaults = UserDefaults(suiteName: suite)!

                    // On disk: a server that the user renamed since, its first metric, and a server with a metric
                    // that the old data does not know.
                    let own = server("own.example", "own", port: 2201)
                    let renamed = server("a.example", "renamed", port: 2202)
                    let added = server("b.example", "b", port: 2203), last = server("c.example", "c", port: 2204)
                    let ownMetric = metric(0, own.id, cpu: 9, memory: 9)
                    let stored = metric(1, renamed.id, cpu: 1, memory: 2)
                    let zero = metric(2, added.id, cpu: 0, memory: nil), newest = metric(3, last.id, cpu: nil, memory: 0)
                    do {
                        let container = try DataContainer.openPersistentStore(url: store)
                        for row in [own, renamed] { container.mainContext.insert(ServerConfigRecord(from: row)) }
                        for row in [ownMetric, stored] { container.mainContext.insert(MetricRecordData(from: row)) }
                        try container.mainContext.save()
                    }

                    // The old data: all of it, with the ID of one server and of one metric a second time.
                    let servers = try JSONEncoder().encode([
                        server("a.example", "a", port: 2202, id: renamed.id), added,
                        server("again.example", "again", port: 2205, id: added.id), last,
                    ])
                    let metrics = try JSONEncoder().encode([
                        stored, zero, metric(4, last.id, cpu: 77, memory: 77, id: zero.id), newest,
                    ])
                    func putOldDataBack() {
                        defaults.set(servers, forKey: serversKey)
                        defaults.set(metrics, forKey: metricsKey)
                    }
                    putOldDataBack()
                    defaults.set("kept", forKey: "com.nodex.other")

                    /// Opens the store anew, as a launch does, migrates, and counts the saves. `failing` is the
                    /// number of the save that fails.
                    @MainActor func launch(failing: Int? = nil) throws -> Int {
                        let container = try DataContainer.openPersistentStore(url: store)
                        // A context is only valid while its container lives.
                        defer { withExtendedLifetime(container) {} }
                        var saves = 0
                        DataMigration.migrateIfNeeded(context: container.mainContext, defaults: defaults, save: {
                            saves += 1
                            if saves == failing { throw Boom() }
                            try $0.save()
                        })
                        return saves
                    }
                    /// Opens the store anew and compares every row in it with the expected ones.
                    @MainActor func report(_ step: String, saves: Int, metrics expected: [MetricRecord]) throws {
                        let container = try DataContainer.openPersistentStore(url: store)
                        defer { withExtendedLifetime(container) {} }
                        let servers = try container.mainContext.fetch(FetchDescriptor<ServerConfigRecord>())
                            .map { $0.toHostConfig() }.sorted { $0.port < $1.port }
                        let metrics = try container.mainContext.fetch(FetchDescriptor<MetricRecordData>())
                            .map { text($0.toMetricRecord()) }.sorted()
                        let exact = (servers == [own, renamed, added, last], metrics == expected.map(text))
                        let left = [serversKey, metricsKey].map { defaults.data(forKey: $0) != nil }
                        print("RESULT:\\(step) saves=\\(saves) servers=\\(exact.0) metrics=\\(exact.1) left=\\(left) marked=\\(defaults.bool(forKey: markerKey))")
                        if !exact.0 { print("  servers: \\(servers.map { $0.hostname + " " + $0.displayName })") }
                        if !exact.1 { print("  metrics: \\(metrics)") }
                    }

                    try report("failed", saves: try launch(failing: 2), metrics: [ownMetric, stored])
                    print("RESULT:unchanged=\\(defaults.data(forKey: metricsKey) == metrics)")
                    let all = [ownMetric, stored, zero, newest]
                    try report("retry", saves: try launch(), metrics: all)
                    // The marker stops a later launch, even with old data there.
                    putOldDataBack()
                    try report("marked", saves: try launch(), metrics: all)
                    // Without the marker the same data goes through once more and adds nothing.
                    defaults.removeObject(forKey: markerKey)
                    try report("again", saves: try launch(), metrics: all)
                    print("RESULT:other=\\(defaults.string(forKey: "com.nodex.other") ?? "nil")")

                    defaults.removePersistentDomain(forName: suite)
                    try? FileManager.default.removeItem(at: directory)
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

        let expected = [
            "failed saves=2 servers=true metrics=true left=[false, true] marked=false",
            "unchanged=true",
            "retry saves=1 servers=true metrics=true left=[false, false] marked=true",
            "marked saves=0 servers=true metrics=true left=[true, true] marked=true",
            "again saves=2 servers=true metrics=true left=[false, false] marked=true",
            "other=kept",
        ].map { "RESULT:" + $0 }
        let results = output.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("RESULT:") }
        #expect(results == expected, "\(output)")
    }

    // MARK: - Source shape (comments and strings stripped, so a commented-out call cannot satisfy these)

    @Test
    func persistenceFailuresAreNotSwallowedInTheOwnedStores() throws {
        let keys = try Self.stripped("Nodex/Models/Stores/SSHKeyStore.swift")
        let metrics = try Self.stripped("Nodex/Models/Stores/MetricsStore.swift")
        let trust = try Self.stripped("Nodex/Models/Stores/HostKeyTrustStore.swift")
        let migration = try Self.stripped("Nodex/Models/Data/DataMigration.swift")
        let presentation = try Self.stripped("Nodex/UI/Navigation/HostKeyPromptPresentation.swift")
        let library = try Self.stripped("Nodex/UI/Screens/Settings/SSHKeyLibraryView.swift")

        // Item 15: the key row goes first, the Keychain item only after the save, and the caller hears about it.
        #expect(keys.contains("StorePersistence.deleteRow("))
        #expect(!keys.contains("try? context.save()"))
        #expect(library.contains("try keyStore.delete("))
        #expect(!metrics.contains("try? context."))
        #expect(!trust.contains("try? context.save()"))
        // Item 16.
        #expect(migration.contains("StorePersistence.commitThrowing("))
        // Item 34: no empty catch; the failure is shown.
        #expect(presentation.contains("StorePersistence.attempt("))
        #expect(presentation.range(of: "catch\\s*\\{\\s*\\}", options: .regularExpression) == nil)
        // Item 31: one retention rule for memory and disk.
        #expect(!metrics.contains("maxRecordsPerServer"))
    }
}
