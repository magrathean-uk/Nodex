import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #176: the app's importer on the real ServerPersistenceStore, with SwiftData in memory and a vault in
/// memory. A read-only context on a file-backed store refuses saves. The view model is a stand-in for the stored
/// state; its server functions are cut from the app's source.
struct SSHConfigImportStoreTests {
    static let sourceFiles = ServerPersistenceOrderTests.sourceFiles + ["Nodex/App/AppViewModel+SSHConfigImport.swift"]

    static func program() throws -> String {
        let members = try [
            "func selectServer(", "func loadServers()", "func retryServerLoad()", "func setModelContext(",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/App/AppViewModel+ServerList.swift") }
        return prelude + "\nextension AppViewModel {\n" + members.joined(separator: "\n\n") + "\n}\n" + scenarios
    }

    static let prelude = """
    import Darwin
    import Foundation
    import NodexCore
    import SwiftData

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        private var items: [String: Data] = [:]
        func save(id: String, data: Data) throws { items[id] = data }
        func read(id: String) -> Data? { items[id] }
        func presence(id: String) -> SecureItemPresence { items[id] == nil ? .absent : .present }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
    }

    @MainActor enum NodexShortcutServerCatalogStore {
        static var selected: UUID?
        static func selectedServerID() -> UUID? { selected }
    }

    enum HapticEvent { case warning }

    @MainActor final class AppViewModel {
        let serverStore = ServerPersistenceStore(credentialVault: CredentialStore(secureStore: MemorySecureStore()))
        let metricsStore = MetricsStore.shared
        var modelContext: ModelContext?
        var servers: [HostConfig] = []
        var favoriteServerIDs: Set<UUID> = []
        var selectedServerID: UUID?
        var serversLoadFailed = false
        var isDemoMode = false
        var disconnects = 0
        static let demoServerConfig = makeServer("demo.example")
        var hostConfig: HostConfig { servers.first ?? Self.demoServerConfig }
        func disconnect() { disconnects += 1 }
        func triggerHaptic(_ event: HapticEvent) {}
        /// As in the app: the catalogue also keeps the selection for the next launch.
        func updateSystemSurfaceCatalog() { NodexShortcutServerCatalogStore.selected = selectedServerID }
    }

    @MainActor func makeServer(_ host: String) -> HostConfig {
        HostConfig(
            id: UUID(), displayName: host, hostname: host, port: 22, username: "ops",
            pollIntervalSeconds: 5, alertLookbackMinutes: 60
        )
    }

    """

    static let scenarios = """

    struct Unreadable: Error {}

    Task { @MainActor in
        do {
            let schema = Schema([
                ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
            ])
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-import-\\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            func open(allowsSave: Bool) throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration(
                    "import", schema: schema, url: temp.appendingPathComponent("import.store"),
                    allowsSave: allowsSave, cloudKitDatabase: .none
                )])
            }
            func inMemory() throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            }
            /// The host names that a fresh context on the same container reads, so only saved rows.
            func durable(_ container: ModelContainer) throws -> String {
                let rows = try ModelContext(container).fetch(FetchDescriptor<ServerConfigRecord>())
                return rows.map(\\.hostname).sorted().joined(separator: ",")
            }
            @MainActor func listed(_ model: AppViewModel) -> String { model.servers.map(\\.hostname).joined(separator: ",") }
            @MainActor func selected(_ model: AppViewModel) -> String {
                model.servers.first { $0.id == model.selectedServerID }?.hostname ?? (model.selectedServerID == nil ? "none" : "missing")
            }
            let hosts = [
                SSHConfigHostCandidate(alias: "c", hostname: "c.example", username: "ops"),
                SSHConfigHostCandidate(alias: "d", hostname: "d.example", username: "ops"),
            ]

            // Saved, then the same text again: no second copy.
            do {
                let container = try inMemory()
                let model = AppViewModel()
                model.setModelContext(container.mainContext)
                let first = model.importSSHConfigHosts(hosts)
                let again = model.importSSHConfigHosts(hosts)
                print("repeat:added=\\(first.added),again=\\(again.added),skipped=\\(again.skipped),rows=\\(try durable(container)),selected=\\(selected(model))")
            }

            // Every save is refused, then the same text goes through. Another store's change stays pending.
            do {
                let writable = try open(allowsSave: true)
                let readOnly = try open(allowsSave: false)
                let model = AppViewModel()
                model.setModelContext(readOnly.mainContext)
                readOnly.mainContext.insert(KnownHostTrustEventRecord(
                    host: "a.example", port: 22, username: "ops", keyType: "ssh-ed25519", fingerprint: "SHA256:abc",
                    actionRaw: "trusted"
                ))
                let refused = model.importSSHConfigHosts(hosts)
                let pendingRows = try readOnly.mainContext.fetch(FetchDescriptor<ServerConfigRecord>()).count
                let pendingEvents = try readOnly.mainContext.fetch(FetchDescriptor<KnownHostTrustEventRecord>()).count
                print("refused:added=\\(refused.added),notSaved=\\(refused.notSaved),listed=\\(listed(model)),rows=\\(try durable(writable)),selected=\\(selected(model)),pendingRows=\\(pendingRows),pendingEvents=\\(pendingEvents)")
                model.serverStore.setModelContext(writable.mainContext)
                let retry = model.importSSHConfigHosts(hosts)
                print("retry:added=\\(retry.added),notSaved=\\(retry.notSaved),listed=\\(listed(model)),rows=\\(try durable(writable)),selected=\\(selected(model))")
            }

            // The saved servers could not be read at launch: the import reads them first, so c is no new host and
            // the server that was selected before stays selected.
            do {
                let container = try inMemory()
                let earlier = AppViewModel()
                earlier.setModelContext(container.mainContext)
                _ = earlier.serverStore.add(makeServer("a.example"))
                let c = makeServer("c.example")
                _ = earlier.serverStore.add(c)
                NodexShortcutServerCatalogStore.selected = c.id
                let model = AppViewModel()
                model.modelContext = container.mainContext
                model.serverStore.setModelContext(container.mainContext)
                model.serverStore.load { _ in throw Unreadable() }
                model.serversLoadFailed = model.serverStore.loadFailed
                let summary = model.importSSHConfigHosts(hosts)
                print("unread:added=\\(summary.added),skipped=\\(summary.skipped),rows=\\(try durable(container)),selected=\\(selected(model)),disconnects=\\(model.disconnects)")
            }
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    @Test(.timeLimit(.minutes(5)))
    func onlySavedRowsCount() throws {
        let output = try SourceHarness.run(sourceFiles: Self.sourceFiles, program: Self.program(), linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        for line in [
            "repeat:added=2,again=0,skipped=2,rows=c.example,d.example,selected=c.example",
            "refused:added=0,notSaved=2,listed=,rows=,selected=none,pendingRows=0,pendingEvents=1",
            "retry:added=2,notSaved=0,listed=c.example,d.example,rows=c.example,d.example,selected=c.example",
            "unread:added=1,skipped=1,rows=a.example,c.example,d.example,selected=c.example,disconnects=0",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
