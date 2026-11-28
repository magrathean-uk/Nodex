import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #15: turning demo mode off must remove the demo server from the store,
/// so it does not come back on the next add or update, or after relaunch.
struct DemoModeDisableTests {
    @Test
    func disableDemoModeRemovesTheDemoServerThroughTheStore() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Demo.swift"),
            encoding: .utf8
        )
        let start = try #require(text.range(of: "func disableDemoMode("))
        let end = try #require(text.range(of: "func resetAppData(", range: start.upperBound..<text.endIndex))
        let body = String(text[start.upperBound..<end.lowerBound])

        #expect(body.contains("serverStore.delete(demoID"))
        #expect(body.contains("servers = serverStore.servers"))
        #expect(!body.contains("servers.removeAll"))
    }

    @Test(.timeLimit(.minutes(5)))
    func demoServerStaysGoneAfterAddingARealServerAndRelaunching() throws {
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
                func delete(id: String) { items.removeValue(forKey: id) }
                func deleteAll() { items.removeAll() }
            }

            @MainActor
            func server(_ id: UUID, name: String, host: String) -> HostConfig {
                HostConfig(
                    id: id,
                    displayName: name,
                    hostname: host,
                    port: 22,
                    username: "demo",
                    authMethod: .none,
                    pollIntervalSeconds: 2,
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
                    let container = try ModelContainer(
                        for: schema,
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                    )
                    let context = container.mainContext
                    KnownHostsStore.shared.configure(context: context)
                    MetricsStore.shared.setModelContext(context)
                    let vault = CredentialStore(secureStore: MemorySecureStore())

                    let serverStore = ServerPersistenceStore(credentialVault: vault)
                    serverStore.setModelContext(context)
                    let demoID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
                    let demo = server(demoID, name: "Demo Server", host: "demo.nodex.app")
                    let metricsStore = MetricsStore.shared

                    // enableDemoMode()
                    serverStore.add(demo)
                    var servers = serverStore.servers

                    // disableDemoMode(removeDemoServer: true), as in AppViewModel+Demo.swift
                    serverStore.delete(demoID, metricsStore: metricsStore)
                    servers = serverStore.servers
                    serverStore.save()
                    let listedAfterDisable = servers.contains { $0.id == demoID }

                    // addServer(_:) for a real server
                    serverStore.add(server(UUID(), name: "Real", host: "real.example"))
                    servers = serverStore.servers
                    let listedAfterAdd = servers.contains { $0.id == demoID }

                    // Relaunch: a fresh store loads from the same container.
                    let relaunched = ServerPersistenceStore(credentialVault: vault)
                    relaunched.setModelContext(context)
                    relaunched.load()
                    let listedAfterRelaunch = relaunched.servers.contains { $0.id == demoID }
                    let realCount = relaunched.servers.count

                    print("\\(listedAfterDisable),\\(listedAfterAdd),\\(listedAfterRelaunch),\\(realCount)")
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
        #expect(lastLine == "false,false,false,1")
    }
}
