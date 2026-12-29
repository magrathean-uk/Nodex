import Foundation
import Testing

@testable import NodexLogicChecks

/// Stored data against the real stores: Reset App leaves no row of any model behind, a failed load is not
/// an empty server list, and thinning keeps every reading when core and slow rows alternate.
/// One at a time: the programs share one settings domain, where the favourites live.
@Suite(.serialized)
struct StoredDataSafetyTests {
    private static let storeSources = ServerPersistenceOrderTests.sourceFiles + ["Nodex/Models/Data/DataContainer.swift"]

    private static let prelude = """
    import Darwin
    import Foundation
    import NodexCore
    import SwiftData

    struct Boom: Error {}

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        private var items: [String: Data] = [:]
        func save(id: String, data: Data) throws { items[id] = data }
        func read(id: String) -> Data? { items[id] }
        func presence(id: String) -> SecureItemPresence { items[id] == nil ? .absent : .present }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
    }

    let directory = harnessDirectory

    @MainActor func makeStore(_ container: ModelContainer) -> ServerPersistenceStore {
        let store = ServerPersistenceStore(credentialVault: CredentialStore(secureStore: MemorySecureStore()))
        store.setModelContext(container.mainContext)
        return store
    }
    @MainActor func server(_ name: String, _ host: String) -> HostConfig {
        HostConfig(id: UUID(), displayName: name, hostname: host, port: 22, username: "admin",
                   pollIntervalSeconds: 5, alertLookbackMinutes: 60)
    }

    """

    private static func run(_ sources: [String], _ body: String) throws -> [String] {
        let program = prelude + """
        Task { @MainActor in
            do {
        \(body)
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        dispatchMain()
        """
        return try SourceHarness.run(sourceFiles: sources, program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The schema's own model list is counted, so a model added later fails here until the reset clears it.
    @Test(.timeLimit(.minutes(5)))
    func resetClearsEveryModelAndTheServersStayGone() throws {
        let lines = try Self.run(Self.storeSources, """
                let container = try DataContainer.openPersistentStore(url: directory.appendingPathComponent("Reset.store"))
                KnownHostsStore.shared.configure(context: container.mainContext)
                MetricsStore.shared.setModelContext(container.mainContext)
                @MainActor func count<Model: PersistentModel>(_: Model.Type) throws -> Int {
                    try ModelContext(container).fetchCount(FetchDescriptor<Model>())
                }
                @MainActor func counts() throws -> [Int] {
                    var result: [Int] = []
                    for model in NodexCurrentSchema.models { result.append(try count(model)) }
                    return result
                }

                let store = makeStore(container)
                store.load()
                let first = server("First", "192.0.2.10")
                store.add(first)
                store.add(server("Second", "192.0.2.11"))
                store.toggleFavorite(first.id)
                try KnownHostsStore.shared.upsert(
                    host: "192.0.2.10", port: 22, username: "admin",
                    info: HostKeyInfo(keyType: "ssh-ed25519", fingerprint: "SHA256:abc", publicKey: "ssh-ed25519 AAAA"))
                let seed = ModelContext(container)
                seed.insert(SSHKeyRecord(name: "Key", fingerprint: "SHA256:key", keychainID: "key", keyType: "ed25519"))
                seed.insert(MetricRecordData(serverId: first.id, timestamp: Date(), cpuUsage: 1, memoryUsage: 1, diskUsage: 1))
                try seed.save()
                let before = try counts()
                print("seeded=\\(!before.contains(0))")

                let refused = store.reset(save: { _ in throw Boom() })
                print("refused=\\(refused) unchanged=\\(try counts() == before) listed=\\(store.servers.count) favourite=\\(store.isFavorite(first.id))")

                let history = MetricsStore.shared.resetAll()
                let done = store.reset()
                print("done=\\(done && history) left=\\(try counts().reduce(0, +)) listed=\\(store.servers.count) favourite=\\(store.isFavorite(first.id))")

                // What brought the servers back: a later save of the store's own list.
                store.save()
                let relaunched = makeStore(container)
                relaunched.load()
                print("relaunched=\\(relaunched.servers.count) again=\\(store.reset())")
        """)
        #expect(lines == [
            "seeded=true",
            "refused=false unchanged=true listed=2 favourite=true",
            "done=true left=0 listed=0 favourite=false",
            "relaunched=0 again=true",
        ])
    }

    /// The reset before a UI test, in Debug builds. It also has to clear a model that is added later.
    @Test(.timeLimit(.minutes(5)))
    func theDebugResetClearsEveryModel() throws {
        let path = "Nodex/App/UITestBootstrap.swift"
        let reset = try ConnectionLifecycleRuntimeTests.declaration("static func resetPersistentStateIfNeeded(", in: path)
        let deleteAll = try ConnectionLifecycleRuntimeTests.declaration("private static func deleteAll<", in: path)
        // This program shares the login Keychain of the Mac it runs on, so that one call is left out.
        let keychain = "KeychainHelper.deleteAll()"
        #expect(reset.contains(keychain))
        let lines = try Self.run(Self.storeSources, """
                /// The real one needs the key parser.
                @MainActor enum SSHKeyStore {
                    struct Library { func configure(context: ModelContext) {} }
                    static let shared = Library()
                }
                @MainActor enum DebugReset {
                    static let isEnabled = true, shouldResetPersistentState = true
                    \(reset.replacingOccurrences(of: keychain, with: ""))
                    \(deleteAll)
                }
                let container = try DataContainer.openPersistentStore(url: directory.appendingPathComponent("Debug.store"))
                let seed = ModelContext(container)
                seed.insert(ServerConfigRecord(from: server("First", "192.0.2.10")))
                seed.insert(KnownHostKeyRecord(
                    host: "192.0.2.10", port: 22, username: "admin", keyType: "ssh-ed25519", fingerprint: "SHA256:abc",
                    publicKey: "ssh-ed25519 AAAA"))
                seed.insert(KnownHostTrustEventRecord(
                    host: "192.0.2.10", port: 22, username: "admin", keyType: "ssh-ed25519", fingerprint: "SHA256:abc",
                    actionRaw: "trusted"))
                seed.insert(SSHKeyRecord(name: "Key", fingerprint: "SHA256:key", keychainID: "key", keyType: "ed25519"))
                seed.insert(MetricRecordData(serverId: UUID(), timestamp: Date(), cpuUsage: 1, memoryUsage: 1, diskUsage: 1))
                try seed.save()
                @MainActor func rows(of kind: any PersistentModel.Type) throws -> Int {
                    func count<Model: PersistentModel>(_: Model.Type) throws -> Int {
                        try ModelContext(container).fetchCount(FetchDescriptor<Model>())
                    }
                    return try count(kind)
                }
                var seeded: [Int] = [], left: [String] = []
                for model in NodexCurrentSchema.models { seeded.append(try rows(of: model)) }
                DebugReset.resetPersistentStateIfNeeded(using: container)
                for model in NodexCurrentSchema.models where try rows(of: model) > 0 { left.append("\\(model)") }
                print("seeded=\\(seeded) left=\\(left)")
        """)
        #expect(lines == ["seeded=[1, 1, 1, 1, 1] left=[]"])
    }

    /// Rows with old dates and with values that the app no longer reads, as an earlier version left them.
    private static let seedOldRows = """
                let container = try DataContainer.openPersistentStore(url: directory.appendingPathComponent("Rows.store"))
                KnownHostsStore.shared.configure(context: container.mainContext)
                MetricsStore.shared.setModelContext(container.mainContext)
                let hosts = (1...3).map { server("Server \\($0)", "192.0.2.\\($0)") }
                let seed = ModelContext(container)
                for (index, host) in hosts.enumerated() {
                    let record = ServerConfigRecord(from: host)
                    record.createdAt = Date(timeIntervalSince1970: 1_600_000_000 + Double(index))
                    record.lastConnectedAt = Date(timeIntervalSince1970: 1_650_000_000 + Double(index))
                    record.hasLsblkJSON = true
                    record.hasIPJSON = true
                    seed.insert(record)
                }
                try seed.save()
                /// The rows as saved, oldest first, and whether each still has what only the row knows.
                @MainActor func saved() throws -> String {
                    let records = try ModelContext(container).fetch(
                        FetchDescriptor<ServerConfigRecord>(sortBy: [SortDescriptor(\\.createdAt)]))
                    return records.map { record in
                        let index = hosts.firstIndex { $0.id == record.id } ?? -1
                        let kept = record.createdAt == Date(timeIntervalSince1970: 1_600_000_000 + Double(index))
                            && record.lastConnectedAt == Date(timeIntervalSince1970: 1_650_000_000 + Double(index))
                            && record.hasLsblkJSON && record.hasIPJSON
                        return "\\(record.displayName)=\\(kept)"
                    }.joined(separator: ",")
                }
                let store = makeStore(container)
                store.load()
                let first = hosts[0], second = hosts[1]

    """

    /// Selecting another server saves the list as it is. An edit writes its own row and nothing else.
    @Test(.timeLimit(.minutes(5)))
    func aSaveWritesOnlyTheRowsThatChanged() throws {
        let lines = try Self.run(Self.storeSources, Self.seedOldRows + """
                @MainActor func save(_ label: String) {
                    let done = store.save { context in
                        print("\\(label) new=\\(context.insertedModelsArray.count) changed=\\(context.changedModelsArray.count) deleted=\\(context.deletedModelsArray.count)")
                        try context.save()
                    }
                    if !done { print("\\(label) refused") }
                }
                save("selection")
                print("selected", try saved())

                var capabilities = ServerCapabilities()
                capabilities.hasDocker = true
                capabilities.kernel = "6.1"
                print("update=\\(store.update(second.id, [.capabilities(capabilities), .pollIntervalSeconds(30)]))")
                var edited = store.server(for: second.id)!
                edited.displayName = "Renamed"
                edited.authMethod = .keyData(keychainID: "key")
                print("edit=\\(store.commitCredentials(edited))")
                save("again")
                let relaunched = makeStore(container)
                relaunched.load()
                print("same=\\(relaunched.servers == store.servers) docker=\\(relaunched.server(for: second.id)?.capabilities?.hasDocker ?? false)")

                // Capabilities that were taken back leave none of their values in the row.
                store.update(second.id, [.capabilities(nil)])
                let cleared = makeStore(container)
                cleared.load()
                print("cleared=\\(cleared.server(for: second.id)?.capabilities == nil)")
                // A row reads these back as none, which must not look like a change at every save.
                var manager = ServerCapabilities()
                manager.packageManager = .apt
                store.update(second.id, [.capabilities(manager)])
                save("manager")
                store.add(server("New", "192.0.2.9"))
                store.delete(first.id, metricsStore: MetricsStore.shared)
                print("after", try saved())
        """)
        #expect(lines == [
            "selection new=0 changed=0 deleted=0",
            "selected Server 1=true,Server 2=true,Server 3=true",
            "update=true", "edit=true",
            "again new=0 changed=0 deleted=0",
            "same=true docker=true",
            "cleared=true",
            "manager new=0 changed=0 deleted=0",
            "after Renamed=true,Server 3=true,New=false",
        ], "\(lines)")
    }

    @Test(.timeLimit(.minutes(5)))
    func aUsernameEditKeepsItsBytesThroughSaveAndRollback() throws {
        let lines = try Self.run(Self.storeSources, """
                let url = directory.appendingPathComponent("Username.store")
                let container = try DataContainer.openPersistentStore(url: url)
                let store = makeStore(container)
                store.load()
                var original = server("Server", "192.0.2.10")
                original.username = "caf\\u{E9}"
                var edited = original
                edited.username = "cafe\\u{301}"
                print("equal=\\(original == edited) added=\\(store.add(original)) edited=\\(store.commitCredentials(edited))")

                @MainActor func hasEditedUsername(_ context: ModelContext) throws -> Bool {
                    let rows = try context.fetch(FetchDescriptor<ServerConfigRecord>())
                    return rows.count == 1 && rows.first?.username.utf8.elementsEqual(edited.username.utf8) == true
                }
                print("saved=\\(try hasEditedUsername(ModelContext(container)))")
                _ = store.save { context in
                    print("unchanged=\\(!context.hasChanges)")
                    try context.save()
                }

                let readOnly = try ModelContainer(for: container.schema, configurations: [ModelConfiguration(
                    schema: container.schema, url: url, allowsSave: false, cloudKitDatabase: .none)])
                store.setModelContext(readOnly.mainContext)
                store.load()
                let refused = !store.commitCredentials(original)
                let inMemory = store.server(for: original.id)?.username.utf8.elementsEqual(edited.username.utf8) == true
                print("refused=\\(refused) listed=\\(inMemory) restored=\\(try hasEditedUsername(readOnly.mainContext))")
        """)
        #expect(lines == [
            "equal=true added=true edited=true", "saved=true", "unchanged=true", "refused=true listed=true restored=true",
        ])
    }

    /// A refused save puts the rows back with their dates, so a deletion that failed does not move its server to the
    /// end of the list. A list that could not be read still deletes nothing.
    @Test(.timeLimit(.minutes(5)))
    func aRefusedSaveKeepsTheOldRowsWhole() throws {
        let lines = try Self.run(Self.storeSources, Self.seedOldRows + """
                let readOnly = try ModelContainer(for: container.schema, configurations: [ModelConfiguration(
                    schema: container.schema, url: directory.appendingPathComponent("Rows.store"), allowsSave: false,
                    cloudKitDatabase: .none)])
                store.setModelContext(readOnly.mainContext)
                print("delete=\\(store.delete(first.id, metricsStore: MetricsStore.shared))")
                print("update=\\(store.update(second.id, [.pollIntervalSeconds(30)]))")
                let pending = try readOnly.mainContext.fetch(
                    FetchDescriptor<ServerConfigRecord>(sortBy: [SortDescriptor(\\.createdAt)]))
                print("pending", pending.map(\\.displayName).joined(separator: ","), pending.allSatisfy(\\.hasIPJSON),
                    pending.map { $0.toHostConfig() } == hosts)
                print("listed", store.servers == hosts, try saved())

                let failed = makeStore(container)
                failed.load(fetch: { _ in throw Boom() })
                print("failed=\\(failed.loadFailed) saved=\\(failed.save())", try saved())

                // The rows are back, so nothing of the refused deletion is left for a row made later under the same ID.
                store.setModelContext(container.mainContext)
                store.load()
                print("reset=\\(store.reset())")
                store.add(first)
                let made = try ModelContext(container).fetch(FetchDescriptor<ServerConfigRecord>())
                print("made", made.count, made.contains { $0.hasIPJSON || $0.lastConnectedAt != nil })
        """)
        #expect(lines == [
            "delete=false", "update=false",
            "pending Server 1,Server 2,Server 3 true true",
            "listed true Server 1=true,Server 2=true,Server 3=true",
            "failed=true saved=false Server 1=true,Server 2=true,Server 3=true",
            "reset=true", "made 1 false",
        ], "\(lines)")
    }

    @Test(.timeLimit(.minutes(5)))
    func aFailedLoadNeitherDeletesServersNorPrunesFavourites() throws {
        let lines = try Self.run(Self.storeSources, """
                let container = try DataContainer.openPersistentStore(url: directory.appendingPathComponent("Load.store"))
                KnownHostsStore.shared.configure(context: container.mainContext)
                @MainActor func rows() throws -> Int {
                    try ModelContext(container).fetchCount(FetchDescriptor<ServerConfigRecord>())
                }
                let original = makeStore(container)
                original.load()
                let first = server("First", "192.0.2.10")
                original.add(first)
                original.add(server("Second", "192.0.2.11"))
                original.toggleFavorite(first.id)

                let store = makeStore(container)
                store.load(fetch: { _ in throw Boom() })
                let saved = store.save()
                store.toggleFavorite(UUID())
                print("failed=\\(store.loadFailed) saved=\\(saved) rows=\\(try rows())")

                // Adding a server reads the rows again first, so it joins the others instead of replacing them.
                store.add(server("Third", "192.0.2.12"))
                print("failed=\\(store.loadFailed) listed=\\(store.servers.count) rows=\\(try rows()) favourite=\\(store.isFavorite(first.id))")
        """)
        #expect(lines == [
            "failed=true saved=false rows=2",
            "failed=false listed=3 rows=3 favourite=true",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func thinningKeepsCoreAndSlowReadingsInMemoryAndOnDisk() throws {
        let lines = try Self.run(Self.storeSources, """
                let container = try DataContainer.openPersistentStore(url: directory.appendingPathComponent("Thin.store"))
                let id = UUID()
                let now = Date()
                // Two whole windows two days ago: a core row every 10 s, a slow row a second after each sixth one.
                let base = (now.addingTimeInterval(-2 * 86_400).timeIntervalSince1970 / 300).rounded(.down) * 300
                var records: [MetricRecord] = []
                for index in 0..<60 {
                    let at = Date(timeIntervalSince1970: base + Double(index) * 10)
                    records.append(MetricRecord(serverId: id, timestamp: at, cpuUsage: 10, memoryUsage: 20, diskUsage: nil,
                                                networkRxBytes: 1, networkTxBytes: 1))
                    guard index.isMultiple(of: 6) else { continue }
                    records.append(MetricRecord(serverId: id, timestamp: at.addingTimeInterval(1), cpuUsage: nil, memoryUsage: nil,
                                                diskUsage: 30, cpuTemperature: 40, networkRxBytes: nil, networkTxBytes: nil))
                }
                func summary(_ rows: [MetricRecord]) -> String {
                    "rows=\\(rows.count) cpu=\\(rows.compactMap(\\.cpuUsage).count) disk=\\(rows.compactMap(\\.diskUsage).count) temperature=\\(rows.compactMap(\\.cpuTemperature).count)"
                }
                let kept = MetricsRetention.apply(records, now: now)
                print("memory \\(summary(kept)) stable=\\(MetricsRetention.apply(kept, now: now).map(\\.id) == kept.map(\\.id))")

                let seed = ModelContext(container)
                for record in records { seed.insert(MetricRecordData(from: record)) }
                try seed.save()
                // The second pass starts like a relaunch, so it thins what the first one left.
                for pass in 1...2 {
                    MetricsStore.shared.setModelContext(container.mainContext)
                    MetricsStore.shared.addRecord(serverId: id, cpu: 1, memory: 1, disk: nil)
                    MetricsStore.shared.flush()
                    let old = try ModelContext(container).fetch(FetchDescriptor<MetricRecordData>())
                        .map { $0.toMetricRecord() }.filter { $0.timestamp < now.addingTimeInterval(-86_400) }
                    print("disk\\(pass) \\(summary(old)) same=\\(Set(old.map(\\.id)) == Set(kept.map(\\.id)))")
                }
        """)
        #expect(lines == [
            "memory rows=4 cpu=2 disk=2 temperature=2 stable=true",
            "disk1 rows=4 cpu=2 disk=2 temperature=2 same=true",
            "disk2 rows=4 cpu=2 disk=2 temperature=2 same=true",
        ])
    }
}
