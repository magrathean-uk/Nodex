import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #15: turning demo mode off must remove the demo server from the store, so it
/// does not come back on the next add or update, or after relaunch. Installs that kept a
/// stray demo row from older builds lose it on load only while it is still the untouched
/// fixture with no stored credential; an edited row stays for the user to delete.
struct DemoModeDisableTests {
    private static func functionBody(_ text: String, from start: String, to end: String) throws -> String {
        let startRange = try #require(text.range(of: start))
        let endRange = try #require(text.range(of: end, range: startRange.upperBound..<text.endIndex))
        return String(text[startRange.upperBound..<endRange.lowerBound])
    }

    private static func controlFlowLines(_ body: String) -> [String] {
        body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("if ") || $0.hasPrefix("guard ") || $0.hasPrefix("} else") || $0.hasPrefix("return") }
    }

    /// The exit and load paths in AppViewModel (too large for the source harness) must make
    /// the tested store calls, unconditionally apart from the listed branches.
    @Test
    func demoExitAndLoadPathsCallTheStore() throws {
        let demo = try String(contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Demo.swift"), encoding: .utf8)
        let disable = try Self.functionBody(demo, from: "func disableDemoMode(", to: "func resetAppData(")
        #expect(Self.controlFlowLines(disable) == [
            "guard isDemoMode else { return }",
            "if selectedServerID == demoID {",
            "if removeDemoServer {",
            "if selectedServerID == nil {",
        ])
        let removeBlock = try Self.functionBody(disable, from: "if removeDemoServer {", to: "if selectedServerID == nil {")
        #expect(removeBlock.contains("serverStore.delete(demoID, metricsStore: metricsStore)"))
        #expect(removeBlock.contains("servers = serverStore.servers"))
        #expect(!disable.contains("servers.removeAll"))

        let helpers = try String(contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Helpers.swift"), encoding: .utf8)
        let load = try Self.functionBody(helpers, from: "func setModelContext(", to: "func saveAutoConnect(")
        #expect(Self.controlFlowLines(load) == [
            "if isDemoMode && !servers.contains(where: { $0.id == Self.demoServerConfig.id }) {",
            "if !isDemoMode,",
            "if selectedServerID == Self.demoServerConfig.id {",
            "if selectedServerID == nil {",
        ])
        #expect(load.contains("serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)"))
        let loadOrder = ["loadServers()", "if isDemoMode &&", "if !isDemoMode,", "serverStore.removeUntouchedFixture"]
            .map { load.range(of: $0)?.lowerBound }
        #expect(!loadOrder.contains(nil) && loadOrder.map { $0! } == loadOrder.map { $0! }.sorted())
    }

    /// The fixture exactly as AppViewModel declares it.
    private static func demoFixtureExpression() throws -> String {
        let text = try String(contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel.swift"), encoding: .utf8)
        let start = try #require(text.range(of: "static let demoServerConfig = "))
        var depth = 0
        var index = start.upperBound
        var opened = false
        while index < text.endIndex {
            let character = text[index]
            if character == "(" { depth += 1; opened = true }
            if character == ")" { depth -= 1 }
            index = text.index(after: index)
            if opened && depth == 0 { break }
        }
        return String(text[start.upperBound..<index])
    }

    @Test(.timeLimit(.minutes(5)))
    func demoServerStaysGoneAndUntouchedStraysAreRemovedAcrossRelaunches() throws {
        let fixture = try Self.demoFixtureExpression()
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
            func server(_ name: String, host: String) -> HostConfig {
                HostConfig(
                    id: UUID(), displayName: name, hostname: host, port: 22, username: "root",
                    pollIntervalSeconds: 5, alertLookbackMinutes: 60
                )
            }

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodex-demo-\\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            /// A launch: a new container and context on the same on-disk store, and a fresh store load.
            @MainActor
            func launch(_ name: String, vault: any CredentialVault) throws -> (ServerPersistenceStore, ModelContainer) {
                let schema = Schema([
                    ServerConfigRecord.self,
                    MetricRecordData.self,
                    KnownHostKeyRecord.self,
                    KnownHostTrustEventRecord.self,
                ])
                let url = directory.appendingPathComponent("\\(name).store")
                let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: url)])
                let context = ModelContext(container)
                KnownHostsStore.shared.configure(context: context)
                MetricsStore.shared.setModelContext(context)
                let store = ServerPersistenceStore(credentialVault: vault)
                store.setModelContext(context)
                store.load()
                return (store, container)
            }

            Task { @MainActor in
                do {
                    let demo = \(fixture)
                    let demoID = demo.id
                    let metrics = MetricsStore.shared

                    // Exit on this build: enable, disable, add a real server, relaunch.
                    do {
                        let vault = CredentialStore(secureStore: MemorySecureStore())
                        var (store, container) = try launch("exit", vault: vault)
                        store.add(demo)                                  // enableDemoMode()
                        store.delete(demoID, metricsStore: metrics)      // disableDemoMode()
                        store.save()
                        let listedAfterDisable = store.servers.contains { $0.id == demoID }
                        store.add(server("Real", host: "real.example"))  // addServer(_:)
                        let listedAfterAdd = store.servers.contains { $0.id == demoID }
                        _ = container
                        (store, container) = try launch("exit", vault: vault)
                        let listedAfterRelaunch = store.servers.contains { $0.id == demoID }
                        print("exit:\\(listedAfterDisable),\\(listedAfterAdd),\\(listedAfterRelaunch),\\(store.servers.count)")
                    }

                    // Strays left by older builds, loaded on a later launch with demo mode off.
                    @MainActor func stray(_ name: String, edit: (inout HostConfig) -> Void, secret: String?) throws -> String {
                        let vault = CredentialStore(secureStore: MemorySecureStore())
                        var (store, container) = try launch(name, vault: vault)
                        var row = demo
                        edit(&row)
                        store.add(row)
                        store.add(server("Real", host: "real.example"))
                        if let secret { try vault.saveString(secret, id: KeychainID.auth(for: demoID)) }
                        _ = container
                        (store, container) = try launch(name, vault: vault)
                        let removed = store.removeUntouchedFixture(demo, metricsStore: metrics)
                        (store, container) = try launch(name, vault: vault)
                        let present = store.servers.contains { $0.id == demoID }
                        let secretKept = vault.hasSecret(id: KeychainID.auth(for: demoID))
                        return "\\(name):removed=\\(removed),presentAfterRelaunch=\\(present),servers=\\(store.servers.count),secret=\\(secretKept)"
                    }
                    print(try stray("untouched", edit: { _ in }, secret: nil))
                    print(try stray("edited", edit: { $0.hostname = "my.real.host" }, secret: nil))
                    print(try stray("tmux", edit: { $0.tmuxEnabled = true }, secret: nil))
                    print(try stray("credential", edit: { _ in }, secret: "real-password"))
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

        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines.contains("exit:false,false,false,1"), "\(lines)")
        #expect(lines.contains("untouched:removed=true,presentAfterRelaunch=false,servers=1,secret=false"), "\(lines)")
        #expect(lines.contains("edited:removed=false,presentAfterRelaunch=true,servers=2,secret=false"), "\(lines)")
        #expect(lines.contains("tmux:removed=false,presentAfterRelaunch=true,servers=2,secret=false"), "\(lines)")
        #expect(lines.contains("credential:removed=false,presentAfterRelaunch=true,servers=2,secret=true"), "\(lines)")
    }
}
