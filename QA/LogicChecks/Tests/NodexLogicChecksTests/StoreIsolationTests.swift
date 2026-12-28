import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #26 items 15, 16, 31, 34, round 2 (lane I8, D66, D68): time-weighted averages, store writes on
/// short-lived contexts, one-save host-key removal, persisted thinning, bounded retry queue. Real store code.
struct StoreIsolationTests {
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

    // MARK: - High 1: averages weight each sample by the time it covers

    @Test(.timeLimit(.minutes(5)))
    func weekAverageIsTimeWeightedAfterThinningAndIgnoresNonFiniteValues() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources,
            program: """
            import Foundation
            import NodexCore

            let now = Date()
            let serverID = UUID()
            func summary(_ records: [MetricRecord], _ metric: HistoryMetric) -> HistorySeriesSummary {
                let key = HistoryDatasetKey(serverID: serverID, hours: 168, revision: 0)
                let dataset = HistoryDatasetBuilder.build(records.map(\\.observation), key: key, now: now)
                return dataset.series.first { $0.metric == metric }!.summary!
            }
            let samples = 7 * 2880
            var records: [MetricRecord] = []
            // Seven days at 30 s: six days at 0 %, the newest day at 100 %.
            for i in 0..<samples {
                let age = Double(samples - 1 - i) * 30
                records.append(MetricRecord(serverId: serverID, timestamp: now.addingTimeInterval(-age),
                                            cpuUsage: age < 86_400 ? 100 : 0, memoryUsage: 0, diskUsage: 0))
            }
            let thinned = MetricsRetention.apply(records, now: now)
            let week = summary(thinned, .cpu)
            print(String(format: "week avg=%.1f max=%.0f", week.average, week.peak))

            // NaN and infinite samples neither poison the averages nor the maxima.
            let t0 = now.addingTimeInterval(-300)
            let odd = [
                MetricRecord(serverId: serverID, timestamp: t0, cpuUsage: 10, memoryUsage: 40, diskUsage: 5, cpuTemperature: 50),
                MetricRecord(serverId: serverID, timestamp: t0.addingTimeInterval(30), cpuUsage: .nan, memoryUsage: .infinity, diskUsage: 5, cpuTemperature: .nan),
                MetricRecord(serverId: serverID, timestamp: t0.addingTimeInterval(60), cpuUsage: 30, memoryUsage: 40, diskUsage: 5, cpuTemperature: 70),
            ]
            let cpu = summary(odd, .cpu), memory = summary(odd, .memory), temperature = summary(odd, .temperature)
            print(String(format: "odd cpu=%.1f/%.1f mem=%.1f/%.1f temp=%.1f", cpu.average, cpu.peak, memory.average, memory.peak, temperature.average))

            // A polling gap does not stretch one sample over hours: 10 min cap per side. The gaps are 3 h and
            // 10 min, so the samples count for 10, 15 and 5 min; without the cap the average is 47.4.
            let gap = [(240.0, 100.0), (60, 0), (50, 0)].map { minutesAgo, cpu in
                MetricRecord(serverId: serverID, timestamp: now.addingTimeInterval(-minutesAgo * 60), cpuUsage: cpu, memoryUsage: 0, diskUsage: 0)
            }
            print(String(format: "gap avg=%.1f", summary(gap, .cpu).average))
            """,
            linkNodexCore: true
        )

        let lines = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines.first == "week avg=14.3 max=100")
        #expect(lines.dropFirst().first == "odd cpu=20.0/30.0 mem=40.0/40.0 temp=60.0")
        #expect(lines.last == "gap avg=33.3")
    }

    // MARK: - High 2, items 4 and 5: metric writes on a short-lived context

    @Test(.timeLimit(.minutes(5)))
    func metricWritesLeaveUnrelatedStagedWorkAloneThinOnDiskAndBoundTheRetryQueue() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self, ServerConfigRecord.self, SSHKeyRecord.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let shared = container.mainContext
                    let store = MetricsStore.shared
                    store.setModelContext(shared)
                    store.resetAll()
                    var lines: [String] = []

                    func unrelated() -> ServerConfigRecord {
                        ServerConfigRecord(from: HostConfig(id: UUID(), displayName: "staged", hostname: "h", port: 22, username: "u", pollIntervalSeconds: 30, alertLookbackMinutes: 5))
                    }

                    let now = Date()
                    /// What must be on disk of rows with equal readings: every row of the last day and the first row of
                    /// each older 5 minute window. The store's clock runs on after `now`, so the oldest hour of the last
                    /// day may be thinned already.
                    func retained(_ given: [UUID: Date]) -> (must: Set<UUID>, may: Set<UUID>) {
                        var must: Set<UUID> = [], may: Set<UUID> = [], windows: Set<Double> = []
                        for (id, date) in given.sorted(by: { $0.value < $1.value }) {
                            let age = now.timeIntervalSince(date)
                            if age > 7 * 86_400 { continue }
                            let isFirst = windows.insert((date.timeIntervalSince1970 / 300).rounded(.down)).inserted
                            if age <= 23 * 3600 || (isFirst && age > 86_400) { must.insert(id) }
                            else if age <= 86_400 { may.insert(id) }
                        }
                        return (must, may)
                    }
                    /// Compares the rows that a new context reads with those that must be there, one by one.
                    func onDisk(_ server: UUID, _ given: [UUID: Date]) throws -> String {
                        let ids = try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>())
                            .filter { $0.serverId == server }.map(\\.id)
                        let saved = Set(ids), (must, may) = retained(given)
                        let expired = saved.filter { given[$0].map { now.timeIntervalSince($0) > 7 * 86_400 } ?? false }
                        return "lost=\\(must.subtracting(saved).count) extra=\\(saved.subtracting(must).subtracting(may).count) "
                            + "repeated=\\(ids.count - saved.count) expired=\\(expired.count)"
                    }
                    func copies(of id: UUID) throws -> Int {
                        try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>(predicate: #Predicate { $0.id == id })).count
                    }

                    // Item 4: three days of 30 s rows on disk and three expired ones; one save thins what retention
                    // would thin.
                    let server = UUID()
                    var given: [UUID: Date] = [:]
                    let ages = (0..<(3 * 2880)).map { Double($0) * 30 } + (0..<3).map { 8 * 86_400 + Double($0) }
                    for age in ages {
                        let row = MetricRecordData(serverId: server, timestamp: now.addingTimeInterval(-age), cpuUsage: 1, memoryUsage: 0, diskUsage: 0)
                        given[row.id] = row.timestamp
                        shared.insert(row)
                    }
                    try shared.save()
                    store.setModelContext(shared)
                    let sample = MetricRecord(serverId: server, timestamp: now, cpuUsage: 5, memoryUsage: 0, diskUsage: 0)
                    given[sample.id] = sample.timestamp
                    store.addRecord(sample)

                    // High 2: an unrelated staged insert survives a failed metric save, and the samples stay queued.
                    shared.insert(unrelated())
                    store.flush(save: { _ in throw Boom() })
                    lines.append("failed staged=\\(shared.insertedModelsArray.count) pending=\\(store.pendingRecordCount) copies=\\(try copies(of: sample.id))")

                    store.flush()
                    lines.append("saved staged=\\(shared.insertedModelsArray.count) pending=\\(store.pendingRecordCount) copies=\\(try copies(of: sample.id)) \\(try onDisk(server, given))")

                    // The cached read path re-thins as samples age past 24 h (clock passed in).
                    let aged = UUID()
                    let base = floor(now.addingTimeInterval(-(23 * 3600 + 50 * 60)).timeIntervalSince1970 / 300) * 300
                    store.addRecord(MetricRecord(serverId: aged, timestamp: Date(timeIntervalSince1970: base + 10), cpuUsage: 1, memoryUsage: 0, diskUsage: 0))
                    store.addRecord(MetricRecord(serverId: aged, timestamp: Date(timeIntervalSince1970: base + 70), cpuUsage: 2, memoryUsage: 0, diskUsage: 0))
                    let fresh = store.records(for: aged, since: .distantPast).count
                    let later = store.records(for: aged, since: .distantPast, now: now.addingTimeInterval(20 * 60)).count
                    lines.append("cache fresh=\\(fresh) aged=\\(later)")

                    // Item 5: a failing disk never lets the queue grow past what retention keeps, and once the disk
                    // works again exactly that is saved.
                    store.setModelContext(shared)
                    store.resetAll()
                    let queued = UUID()
                    let total = 4 * 2880
                    var waiting: [UUID: Date] = [:]
                    for age in (0..<total).map({ Double(total - 1 - $0) * 30 }) + (0..<3).map({ 8 * 86_400 + Double($0) }) {
                        let record = MetricRecord(serverId: queued, timestamp: now.addingTimeInterval(-age), cpuUsage: 1, memoryUsage: 0, diskUsage: 0)
                        waiting[record.id] = record.timestamp
                        store.addRecord(record)
                    }
                    let before = store.pendingRecordCount
                    store.flush(save: { _ in throw Boom() })
                    let after = store.pendingRecordCount
                    let (must, may) = retained(waiting)
                    let isBounded = after >= must.count && after <= must.count + may.count
                    lines.append("queue before=\\(before) after=\\(isBounded ? "bounded" : "\\(after)")")
                    store.flush()
                    lines.append("recovered pending=\\(store.pendingRecordCount) \\(try onDisk(queued, waiting))")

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
            "failed staged=1 pending=1 copies=0",
            "saved staged=1 pending=0 copies=1 lost=0 extra=0 repeated=0 expired=0",
            "cache fresh=2 aged=1",
            "queue before=11523 after=bounded",
            "recovered pending=0 lost=0 extra=0 repeated=0 expired=0",
        ].joined(separator: "\n")
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
    }

    // MARK: - High 2: a failed key-row delete leaves unrelated staged work; the shared context sees a good delete

    @Test(.timeLimit(.minutes(5)))
    func failedRowDeleteKeepsUnrelatedStagedWorkAndGoodDeleteIsVisibleEverywhere() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([SSHKeyRecord.self, ServerConfigRecord.self, MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let shared = container.mainContext
                    let row = SSHKeyRecord(name: "k", fingerprint: "SHA256:x", keychainID: "kc", keyType: "ed25519")
                    shared.insert(row)
                    try shared.save()

                    shared.insert(ServerConfigRecord(from: HostConfig(id: UUID(), displayName: "staged", hostname: "h", port: 22, username: "u", pollIntervalSeconds: 30, alertLookbackMinutes: 5)))
                    var cleared = false
                    do {
                        try StorePersistence.deleteRow(row, in: shared, save: { _ in throw Boom() }, afterSave: { cleared = true })
                    } catch {}
                    let rowsAfterFailure = try ModelContext(container).fetch(FetchDescriptor<SSHKeyRecord>()).count
                    print("failed staged=\\(shared.insertedModelsArray.count) cleared=\\(cleared) rows=\\(rowsAfterFailure)")

                    var order: [String] = []
                    try StorePersistence.deleteRow(row, in: shared, save: { try $0.save(); order.append("save") }, afterSave: { order.append("clear") })
                    let sharedRows = try shared.fetch(FetchDescriptor<SSHKeyRecord>()).count
                    let freshRows = try ModelContext(container).fetch(FetchDescriptor<SSHKeyRecord>()).count
                    print("deleted order=\\(order.joined(separator: ">")) shared=\\(sharedRows) fresh=\\(freshRows) staged=\\(shared.insertedModelsArray.count)")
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

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == [
            "failed staged=1 cleared=false rows=1",
            "deleted order=save>clear shared=0 fresh=0 staged=1",
        ].joined(separator: "\n"))
    }

    // MARK: - High 3: host-key removal is one save, so the audit trail and the stored key agree

    @Test(.timeLimit(.minutes(5)))
    func failedHostKeyRemovalWritesNeitherAuditEntryNorDeletion() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources + ["Nodex/Models/Stores/HostKeyTrustStore.swift"],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([KnownHostKeyRecord.self, KnownHostTrustEventRecord.self, ServerConfigRecord.self, MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let shared = container.mainContext
                    let store = KnownHostsStore.shared
                    store.configure(context: shared)
                    try store.upsert(host: "db.example", port: 22, username: "root",
                                     info: HostKeyInfo(keyType: "ssh-ed25519", fingerprint: "SHA256:abc", publicKey: "ssh-ed25519 AAAA"))

                    @MainActor func forgotten() throws -> Int {
                        try store.recentAuditEvents(limit: 50).filter { $0.action == .forgotten }.count
                    }
                    shared.insert(ServerConfigRecord(from: HostConfig(id: UUID(), displayName: "staged", hostname: "h", port: 22, username: "u", pollIntervalSeconds: 30, alertLookbackMinutes: 5)))

                    var threw = false
                    do { try store.remove(host: "db.example", port: 22, username: "root", save: { _ in throw Boom() }) } catch { threw = true }
                    // An unrelated later save must not carry a leftover deletion or audit row with it.
                    try shared.save()
                    let keysAfterFailure = try ModelContext(container).fetch(FetchDescriptor<KnownHostKeyRecord>()).count
                    let freshAudit = try ModelContext(container).fetch(FetchDescriptor<KnownHostTrustEventRecord>()).filter { $0.actionRaw == HostKeyTrustAuditAction.forgotten.rawValue }.count
                    print("failed threw=\\(threw) keys=\\(keysAfterFailure) count=\\(try store.count()) forgotten=\\(try forgotten()) freshForgotten=\\(freshAudit)")

                    try store.remove(host: "db.example", port: 22, username: "root")
                    print("removed keys=\\(try ModelContext(container).fetch(FetchDescriptor<KnownHostKeyRecord>()).count) count=\\(try store.count()) forgotten=\\(try forgotten())")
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

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == [
            "failed threw=true keys=1 count=1 forgotten=0 freshForgotten=0",
            "removed keys=0 count=0 forgotten=1",
        ].joined(separator: "\n"))
    }

    // MARK: - Round 3: every host-key write goes through a short-lived context

    @Test(.timeLimit(.minutes(5)))
    func failedHostKeyUpsertLeavesNothingStagedSoForgetAndTrustLookupAgree() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.modelSources + ["Nodex/Models/Stores/HostKeyTrustStore.swift"],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([KnownHostKeyRecord.self, KnownHostTrustEventRecord.self, ServerConfigRecord.self, MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let shared = container.mainContext
                    let store = KnownHostsStore.shared
                    store.configure(context: shared)
                    func info(_ fp: String) -> HostKeyInfo { HostKeyInfo(keyType: "ssh-ed25519", fingerprint: fp, publicKey: "ssh-ed25519 AAAA") }
                    try store.upsert(host: "old.example", port: 22, username: "root", info: info("SHA256:old"))

                    @MainActor func lookup(_ host: String) throws -> [String] {
                        try store.candidateSnapshots(host: host, port: 22, username: "root").map(\\.fingerprint)
                    }
                    @MainActor func saved(_ host: String) throws -> Int {
                        try ModelContext(container).fetch(FetchDescriptor<KnownHostKeyRecord>()).filter { $0.host == host }.count
                    }
                    @MainActor func upsertFails(_ host: String, _ fp: String) -> Bool {
                        do { try store.upsert(host: host, port: 22, username: "root", info: info(fp), save: { _ in throw Boom() }); return false } catch { return true }
                    }

                    // A failed new insert and a failed edit of a saved key.
                    let threwNew = upsertFails("new.example", "SHA256:new")
                    let threwEdit = upsertFails("old.example", "SHA256:edited")
                    print("failed new=\\(threwNew) edit=\\(threwEdit) staged=\\(shared.insertedModelsArray.count)/\\(shared.changedModelsArray.count) lookupNew=\\(try lookup("new.example").count) lookupOld=\\(try lookup("old.example")) listed=\\(try store.trustedHosts().count)")

                    try store.remove(host: "new.example", port: 22, username: "root")
                    shared.insert(ServerConfigRecord(from: HostConfig(id: UUID(), displayName: "later", hostname: "h", port: 22, username: "u", pollIntervalSeconds: 30, alertLookbackMinutes: 5)))
                    try shared.save()
                    print("forgot new=\\(try saved("new.example")) lookup=\\(try lookup("new.example").count) old=\\(try saved("old.example")) lookupOld=\\(try lookup("old.example"))")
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

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == [
            "failed new=true edit=true staged=0/0 lookupNew=0 lookupOld=[\"SHA256:old\"] listed=1",
            "forgot new=0 lookup=0 old=1 lookupOld=[\"SHA256:old\"]",
        ].joined(separator: "\n"))
    }

    @Test
    func weightedMeanDoesNotDependOnTheOrderOfSamplesWithEqualTimestamps() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let a = ChartSample(date: start, value: 0), b = ChartSample(date: start, value: 100)
        let c = ChartSample(date: start.addingTimeInterval(60), value: 0)
        for samples in [[a, b, c], [b, a, c], [c, b, a]] {
            #expect(HistoryAveraging.timeWeightedMean(samples) == 50, "\(samples.map(\.value))")
        }
    }

    // MARK: - No rollback on the shared context (comments and strings stripped)

    @Test
    func noStoreRollsBackTheSharedContext() throws {
        for path in [
            "Nodex/Models/Stores/MetricsStore.swift",
            "Nodex/Models/Stores/SSHKeyStore.swift",
            "Nodex/Models/Stores/HostKeyTrustStore.swift",
            "Nodex/Models/Data/DataMigration.swift",
        ] {
            #expect(!(try Self.stripped(path)).contains("rollback"), "\(path) must not roll back the shared context")
        }
    }
}
