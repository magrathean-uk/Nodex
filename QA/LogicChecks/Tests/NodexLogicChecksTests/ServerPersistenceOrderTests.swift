import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #26 items 14 and 30 (D52, D54): the server row is saved before anything it stopped using is
/// forgotten. A read-only context on a file-backed SwiftData store refuses saves; the trust store and
/// a fresh context on the same file stay writable. The checks call the real ServerPersistenceStore.
struct ServerPersistenceOrderTests {
    static let sourceFiles = [
        "Nodex/Models/Stores/ServerPersistenceStore.swift",
        "Nodex/Models/Stores/HostKeyTrustStore.swift",
        "Nodex/Models/Stores/MetricsStore.swift",
        "Nodex/Models/Stores/CredentialStore.swift",
        "Nodex/Models/Data/PersistentModels.swift",
        "Nodex/Models/Data/MetricRecordData.swift",
        "Nodex/Models/Models.swift",
        "Nodex/Core/Utils/Logging.swift",
    ]

    static let program = """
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

    Task { @MainActor in
        do {
            let schema = Schema([
                ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
            ])
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-order-\\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            func open(_ name: String, allowsSave: Bool = true) throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration(
                    name, schema: schema, url: temp.appendingPathComponent(name + ".store"),
                    allowsSave: allowsSave, cloudKitDatabase: .none
                )])
            }
            let secrets = MemorySecureStore()
            let vault = CredentialStore(secureStore: secrets)

            /// A fresh writable store, a read-only context on the same file, and the trust store on the writable one.
            struct Rig {
                let writable: ModelContainer
                let readOnly: ModelContainer
                let store: ServerPersistenceStore
            }
            @MainActor func rig(_ name: String) throws -> Rig {
                let writable = try open(name)
                let readOnly = try open(name, allowsSave: false)
                KnownHostsStore.shared.configure(context: writable.mainContext)
                MetricsStore.shared.setModelContext(writable.mainContext)
                let store = ServerPersistenceStore(credentialVault: vault)
                store.setModelContext(writable.mainContext)
                return Rig(writable: writable, readOnly: readOnly, store: store)
            }
            @MainActor func makeServer(_ user: String, host: String = "db.example", port: Int = 22) throws -> HostConfig {
                let id = UUID()
                try vault.saveString("pw-\\(user)", id: KeychainID.auth(for: id))
                try vault.saveString("sudo-\\(user)", id: KeychainID.sudo(for: id))
                return HostConfig(
                    id: id, displayName: user, hostname: host, port: port, username: user,
                    authMethod: .password(keychainID: KeychainID.auth(for: id)),
                    sudoKeychainID: KeychainID.sudo(for: id),
                    pollIntervalSeconds: 5, alertLookbackMinutes: 60
                )
            }
            @MainActor func trust(_ host: String, _ port: Int = 22) throws {
                try KnownHostsStore.shared.upsert(
                    host: host, port: port, username: "root",
                    info: HostKeyInfo(keyType: "ssh-ed25519", fingerprint: "SHA256:abc", publicKey: "ssh-ed25519 AAAA")
                )
            }
            @MainActor func trusted(_ host: String, _ port: Int = 22) throws -> Bool {
                try KnownHostsStore.shared.fetch(host: host, port: port, username: "root") != nil
            }
            @MainActor func durable(_ rig: Rig) throws -> [HostConfig] {
                let store = ServerPersistenceStore(credentialVault: vault)
                store.setModelContext(ModelContext(rig.writable))
                store.load()
                return store.servers
            }
            /// The two items the row references, each on its own.
            @MainActor func savedItems(of server: HostConfig) -> String {
                func has(_ id: String?) -> Bool { id.flatMap { vault.readString(id: $0) } != nil }
                return "auth=\\(has(server.authMethod.keychainSecretID)),sudo=\\(has(server.sudoKeychainID))"
            }

            // #14: the delete's save is refused. Row, secrets, trust and favourite all stay; once saves work
            // the same delete goes through and then clears everything.
            do {
                let rig = try rig("delete")
                let server = try makeServer("root")
                rig.store.add(server)
                try trust("db.example")
                rig.store.toggleFavorite(server.id)
                rig.store.setModelContext(rig.readOnly.mainContext)
                let first = rig.store.delete(server.id, metricsStore: MetricsStore.shared)
                let pending = try rig.readOnly.mainContext.fetch(FetchDescriptor<ServerConfigRecord>()).map { $0.toHostConfig() }
                print("delFail:result=\\(first),memory=\\(rig.store.server(for: server.id) == server),pending=\\(pending == [server]),durable=\\(try durable(rig) == [server]),\\(savedItems(of: server)),trust=\\(try trusted("db.example")),favourite=\\(rig.store.isFavorite(server.id))")
                rig.store.setModelContext(rig.writable.mainContext)
                let second = rig.store.delete(server.id, metricsStore: MetricsStore.shared)
                print("delRetry:result=\\(second),rows=\\(try durable(rig).count),\\(savedItems(of: server)),trust=\\(try trusted("db.example")),favourite=\\(rig.store.isFavorite(server.id))")
            }

            // The same for a row that still references older item IDs, because they could not be moved. The Keychain
            // cleanup falls back to the usual IDs when it is given none, so only a row like this shows that the
            // delete passes both references.
            do {
                let rig = try rig("deleteOldIDs")
                var server = try makeServer("root")
                try vault.saveString("old-pw", id: "old-auth")
                try vault.saveString("old-sudo", id: "old-sudo")
                server.authMethod = .password(keychainID: "old-auth")
                server.sudoKeychainID = "old-sudo"
                rig.store.add(server)
                rig.store.setModelContext(rig.readOnly.mainContext)
                let first = rig.store.delete(server.id, metricsStore: MetricsStore.shared)
                print("delOldFail:result=\\(first),\\(savedItems(of: server))")
                rig.store.setModelContext(rig.writable.mainContext)
                let second = rig.store.delete(server.id, metricsStore: MetricsStore.shared)
                print("delOldRetry:result=\\(second),\\(savedItems(of: server))")
            }

            // #30: a saved host change forgets the old host and port; a refused one, an untouched one, a
            // same-host-and-port one (case only), an incomplete one and a shared host and port keep it.
            do {
                let rig = try rig("host")
                var moved = try makeServer("root")
                rig.store.add(moved)
                try trust("db.example")
                var edit = moved
                edit.displayName = "renamed"
                let untouched = rig.store.commitCredentials(edit)
                var caseOnly = edit
                caseOnly.hostname = "DB.Example"
                let caseSaved = rig.store.commitCredentials(caseOnly)
                print("hostKept:untouched=\\(untouched),case=\\(caseSaved),trust=\\(try trusted("db.example"))")

                moved = rig.store.server(for: moved.id)!
                var next = moved
                next.hostname = "new.example"
                rig.store.setModelContext(rig.readOnly.mainContext)
                let refused = rig.store.commitCredentials(next)
                print("hostRefused:saved=\\(refused),host=\\(rig.store.server(for: moved.id)?.hostname ?? "nil"),trust=\\(try trusted("db.example"))")
                rig.store.setModelContext(rig.writable.mainContext)
                let saved = rig.store.commitCredentials(next)
                print("hostMoved:saved=\\(saved),old=\\(try trusted("db.example")),host=\\(try durable(rig).first?.hostname ?? "nil")")

                try trust("new.example")
                var port = rig.store.server(for: moved.id)!
                port.port = 2222
                let portSaved = rig.store.commitCredentials(port)
                print("portMoved:saved=\\(portSaved),old=\\(try trusted("new.example")),port=\\(try durable(rig).first?.port ?? 0)")
            }

            // An incomplete edit (blank host) is saved as it is today, but forgets nothing.
            do {
                let rig = try rig("blank")
                let server = try makeServer("root")
                rig.store.add(server)
                try trust("db.example")
                var blank = server
                blank.hostname = "  "
                let saved = rig.store.commitCredentials(blank)
                print("hostBlank:saved=\\(saved),trust=\\(try trusted("db.example"))")
            }

            do {
                let rig = try rig("shared")
                let first = try makeServer("root")
                let second = try makeServer("deploy")
                rig.store.add(first)
                rig.store.add(second)
                try trust("db.example")
                var next = first
                next.hostname = "other.example"
                let saved = rig.store.commitCredentials(next)
                print("hostShared:saved=\\(saved),old=\\(try trusted("db.example"))")
                var follow = second
                follow.hostname = "other.example"
                _ = rig.store.commitCredentials(follow)
                print("hostSharedLast:old=\\(try trusted("db.example"))")
            }
    """ + "\n" + """
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    static let expected = [
        "delFail:result=false,memory=true,pending=true,durable=true,auth=true,sudo=true,trust=true,favourite=true",
        "delRetry:result=true,rows=0,auth=false,sudo=false,trust=false,favourite=false",
        "delOldFail:result=false,auth=true,sudo=true",
        "delOldRetry:result=true,auth=false,sudo=false",
        "hostKept:untouched=true,case=true,trust=true",
        "hostBlank:saved=true,trust=true",
        "hostRefused:saved=false,host=DB.Example,trust=true",
        "hostMoved:saved=true,old=false,host=new.example",
        "portMoved:saved=true,old=false,port=2222",
        "hostShared:saved=true,old=true",
        "hostSharedLast:old=false",
    ]

    @Test(.timeLimit(.minutes(5)))
    func rowSavesBeforeSecretsAndTrustGo() throws {
        let output = try SourceHarness.run(sourceFiles: Self.sourceFiles, program: Self.program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
