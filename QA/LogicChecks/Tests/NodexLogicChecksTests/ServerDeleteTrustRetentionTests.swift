import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #9: deleting one saved server must not forget the trusted host key
/// another saved server on the same host and port still relies on.
struct ServerDeleteTrustRetentionTests {
    @Test(.timeLimit(.minutes(5)))
    func trustRecordSurvivesUntilLastServerForHostAndPortIsDeleted() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/ServerPersistenceStore.swift",
                "Nodex/Models/Stores/HostKeyTrustStore.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Stores/CredentialStore.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Models.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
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

            @MainActor
            func server(_ username: String, host: String, port: Int = 22) -> HostConfig {
                HostConfig(
                    id: UUID(),
                    displayName: username,
                    hostname: host,
                    port: port,
                    username: username,
                    pollIntervalSeconds: 5,
                    alertLookbackMinutes: 60
                )
            }

            Task { @MainActor in
                do {
                    let schema = Schema([
                        ServerConfigRecord.self,
                        MetricRecordData.self,
                        KnownHostKeyRecord.self,
                        KnownHostTrustEventRecord.self,
                    ])
                    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
                    let container = try ModelContainer(for: schema, configurations: [configuration])
                    let context = container.mainContext
                    KnownHostsStore.shared.configure(context: context)
                    MetricsStore.shared.setModelContext(context)

                    let store = ServerPersistenceStore(
                        credentialVault: CredentialStore(secureStore: MemorySecureStore())
                    )
                    store.setModelContext(context)

                    let root = server("root", host: "db.example")
                    let deploy = server("deploy", host: "DB.Example")
                    let otherPort = server("admin", host: "db.example", port: 2222)
                    store.add(root)
                    store.add(deploy)
                    store.add(otherPort)
                    try KnownHostsStore.shared.upsert(
                        host: "db.example",
                        port: 22,
                        username: "root",
                        info: HostKeyInfo(keyType: "ssh-ed25519", fingerprint: "SHA256:abc", publicKey: "ssh-ed25519 AAAA")
                    )

                    @MainActor func trusted() throws -> Bool {
                        try KnownHostsStore.shared.fetch(host: "db.example", port: 22, username: "root") != nil
                    }

                    store.delete(deploy.id, metricsStore: MetricsStore.shared)
                    let keptWhileShared = try trusted()
                    store.delete(otherPort.id, metricsStore: MetricsStore.shared)
                    let keptAfterOtherPortDeleted = try trusted()
                    store.delete(root.id, metricsStore: MetricsStore.shared)
                    let keptAfterLast = try trusted()

                    print("\\(keptWhileShared),\\(keptAfterOtherPortDeleted),\\(keptAfterLast)")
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

        let lastLine = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        #expect(lastLine == "true,true,false")
    }
}
