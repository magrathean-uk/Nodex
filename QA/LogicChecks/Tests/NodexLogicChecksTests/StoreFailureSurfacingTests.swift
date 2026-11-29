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
            try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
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
