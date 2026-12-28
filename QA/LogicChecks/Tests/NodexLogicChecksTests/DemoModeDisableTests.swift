import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #15: turning demo mode off must remove the demo server from the store, so it does
/// not come back on the next add or update, or after relaunch. Only the untouched fixture is
/// ever removed (on Exit, and on load for strays from older builds): a row under the demo ID
/// that differs from the fixture, or that may hold a credential, is a real server and stays.
/// Starting demo never adopts such a row.
struct DemoModeDisableTests {
    /// The text between two markers, or "" when either is missing (so every check still runs).
    private static func functionBody(_ text: String, from start: String, to end: String) -> String {
        guard let startRange = text.range(of: start),
            let endRange = text.range(of: end, range: startRange.upperBound..<text.endIndex)
        else { return "" }
        return String(text[startRange.upperBound..<endRange.lowerBound])
    }

    private static func controlFlowLines(_ body: String) -> [String] {
        body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("if ") || $0.hasPrefix("guard ") || $0.hasPrefix("} else") || $0.hasPrefix("return") }
    }

    private static func ordered(_ text: String, _ needles: [String]) -> Bool {
        let positions = needles.map { text.range(of: $0)?.lowerBound }
        guard !positions.contains(nil) else { return false }
        let found = positions.map { $0! }
        return found == found.sorted()
    }

    private static func source(_ path: String) throws -> String {
        try SourceHarness.text(path)
    }

    /// Finding 3: AppViewModel's entry never adopts a different row under the demo ID, and Exit
    /// removes only the untouched fixture (both through the store functions tested below).
    @Test
    func demoEntryAndExitUseTheFixtureOnlyStoreCalls() throws {
        let demo = try Self.source("Nodex/App/AppViewModel+Demo.swift")
        let enable = Self.functionBody(demo, from: "func enableDemoMode(", to: "func disableDemoMode(")
        #expect(Self.controlFlowLines(enable) == ["guard serverStore.addFixture(Self.demoServerConfig) else {", "return"])
        #expect(Self.ordered(enable, ["guard serverStore.addFixture(Self.demoServerConfig) else {", "isDemoMode = true"]))
        #expect(!enable.contains("serverStore.add(Self.demoServerConfig)"))

        let disable = Self.functionBody(demo, from: "func disableDemoMode(", to: "func resetAppData(")
        #expect(Self.controlFlowLines(disable) == [
            "guard isDemoMode else { return }",
            "if selectedServerID == demoID {",
            "if removeDemoServer {",
            "if selectedServerID == nil {",
        ])
        let removeBlock = Self.functionBody(disable, from: "if removeDemoServer {", to: "if selectedServerID == nil {")
        #expect(removeBlock.contains("serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)"))
        #expect(removeBlock.contains("servers = serverStore.servers"))
        #expect(!removeBlock.contains("serverStore.delete("))
        #expect(!disable.contains("servers.removeAll"))
    }

    /// Every demo action is simulated with success, so no demo screen may say that sudo limits it.
    @Test
    func demoServerIsNotShownAsLimitedBySudo() throws {
        let viewModel = try Self.source("Nodex/App/AppViewModel.swift")
        let access = Self.functionBody(viewModel, from: "var hasSudoAccess: Bool {", to: "var capabilityGuidance")
        #expect(access.range(of: #"isDemoMode\s*\|\| SudoPasswordPolicy\.hasAccess\("#, options: .regularExpression) != nil)
        let actions = try Self.source("Nodex/App/AppViewModel+Services.swift")
        let password = Self.functionBody(actions, from: "func getSudoPassword(", to: "sshClient.")
        #expect(password.contains("if isDemoMode { return"))
    }

    /// Findings 3 and 4: load keeps demo mode only on the exact fixture, then removes an untouched stray.
    @Test
    func loadPathKeepsDemoOnlyOnTheFixtureAndPurgesThroughTheStore() throws {
        let helpers = try Self.source("Nodex/App/AppViewModel+Helpers.swift")
        let load = Self.functionBody(helpers, from: "func setModelContext(", to: "func saveAutoConnect(")
        #expect(Self.controlFlowLines(load) == [
            "guard !serversLoadFailed else { return }",
            "if isDemoMode && serverStore.server(for: Self.demoServerConfig.id) != Self.demoServerConfig {",
            "if !isDemoMode,",
            "if selectedServerID == Self.demoServerConfig.id {",
            "if selectedServerID == nil {",
        ])
        #expect(load.contains("serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)"))
        #expect(Self.ordered(load, ["loadServers()", "guard !serversLoadFailed", "if isDemoMode &&", "if !isDemoMode,", "serverStore.removeUntouchedFixture"]))
    }

    /// Finding 6, and Exit's exact-fixture rule: in demo mode, changes to the demo server stay in
    /// memory (the saved row stays the fixture) and its favourite is not saved.
    @Test
    func demoServerChangesAndFavouriteAreNotSavedInDemoMode() throws {
        let helpers = try Self.source("Nodex/App/AppViewModel+Helpers.swift")
        let update = Self.functionBody(helpers, from: "func updateServerFields(", to: "func commitServerCredentials(")
        let demoBranch = Self.functionBody(update, from: "if isDemoMode && id == Self.demoServerConfig.id {", to: "} else {")
        #expect(demoBranch.contains("servers[idx] = server"))
        #expect(!demoBranch.contains("serverStore."))
        #expect(update.components(separatedBy: "serverStore.update(id, changes)").count - 1 == 1)
        #expect(Self.ordered(update, ["if isDemoMode && id == Self.demoServerConfig.id {", "} else {", "serverStore.update(id, changes)"]))
        let commit = Self.functionBody(helpers, from: "func commitServerCredentials(", to: "private func didSaveServer(")
        let demoCommit = Self.functionBody(commit, from: "if isDemoMode && server.id == Self.demoServerConfig.id {", to: "} else {")
        #expect(demoCommit.contains("servers[idx] = server"))
        #expect(!demoCommit.contains("serverStore."))

        let favourite = Self.functionBody(helpers, from: "func toggleFavoriteServer(", to: "var serversSortedForSwitcher")
        #expect(Self.controlFlowLines(favourite) == ["if isDemoMode && id == Self.demoServerConfig.id {", "return"])
        #expect(Self.ordered(favourite, ["if isDemoMode && id == Self.demoServerConfig.id {", "return", "serverStore.toggleFavorite(id)"]))
    }

    /// The fixture exactly as AppViewModel declares it.
    private static func demoFixtureExpression() throws -> String {
        let text = try SourceHarness.text("Nodex/App/AppViewModel.swift")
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

    static let prelude = """
    import Darwin
    import Foundation
    import NodexCore
    import Security
    import SwiftData

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        private var items: [String: Data] = [:]
        /// Reads of these fail as on a locked device; deletes still work.
        var locked: Set<String> = []
        func save(id: String, data: Data) throws { items[id] = data }
        func read(id: String) -> Data? { locked.contains(id) ? nil : items[id] }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
        func status(id: String) -> OSStatus {
            if locked.contains(id) { return errSecInteractionNotAllowed }
            return items[id] == nil ? errSecItemNotFound : errSecSuccess
        }
        func presence(id: String) -> SecureItemPresence {
            locked.contains(id) ? .unknown : items[id] == nil ? .absent : .present
        }
        func has(_ id: String) -> Bool { items[id] != nil }
    }

    """

    /// This commit's store calls for AppViewModel's demo entry, exit and load paths.
    static let actions = """
    // BEGIN ACTIONS
    @MainActor
    func makeStore(_ secrets: MemorySecureStore) -> ServerPersistenceStore {
        ServerPersistenceStore(credentialVault: CredentialStore(secureStore: secrets), secretLookup: { secrets.status(id: $0) })
    }
    @MainActor func startDemo(_ store: ServerPersistenceStore, _ fixture: HostConfig) -> Bool { store.addFixture(fixture) }
    @MainActor func exitDemo(_ store: ServerPersistenceStore, _ fixture: HostConfig) {
        store.removeUntouchedFixture(fixture, metricsStore: MetricsStore.shared)
    }
    @MainActor func loadPurge(_ store: ServerPersistenceStore, _ fixture: HostConfig) -> Bool {
        store.removeUntouchedFixture(fixture, metricsStore: MetricsStore.shared)
    }
    // END ACTIONS
    """

    static func scenarios(fixture: String) -> String {
        """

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
        func launch(_ name: String, secrets: MemorySecureStore) throws -> (ServerPersistenceStore, ModelContainer) {
            let schema = Schema([
                ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
            ])
            let url = directory.appendingPathComponent("\\(name).store")
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: url)])
            let context = ModelContext(container)
            KnownHostsStore.shared.configure(context: context)
            MetricsStore.shared.setModelContext(context)
            let store = makeStore(secrets)
            store.setModelContext(context)
            store.load()
            return (store, container)
        }

        Task { @MainActor in
            do {
                let demo = \(fixture)
                let demoID = demo.id

                // Start and Exit on this build, add a real server, relaunch.
                do {
                    let secrets = MemorySecureStore()
                    var (store, container) = try launch("exit", secrets: secrets)
                    let started = startDemo(store, demo)
                    exitDemo(store, demo)
                    store.save()
                    let listedAfterDisable = store.servers.contains { $0.id == demoID }
                    store.add(server("Real", host: "real.example"))
                    let listedAfterAdd = store.servers.contains { $0.id == demoID }
                    _ = container
                    (store, container) = try launch("exit", secrets: secrets)
                    let listedAfterRelaunch = store.servers.contains { $0.id == demoID }
                    print("exit:started=\\(started),\\(listedAfterDisable),\\(listedAfterAdd),\\(listedAfterRelaunch),\\(store.servers.count)")
                }

                // Strays left by older builds, loaded on a later launch with demo mode off.
                @MainActor func stray(_ name: String, edit: (inout HostConfig) -> Void, secret: String?) throws -> String {
                    let secrets = MemorySecureStore()
                    var (store, container) = try launch(name, secrets: secrets)
                    var row = demo
                    edit(&row)
                    store.add(row)
                    store.add(server("Real", host: "real.example"))
                    if let secret { try secrets.save(id: KeychainID.auth(for: demoID), data: Data(secret.utf8)) }
                    _ = container
                    (store, container) = try launch(name, secrets: secrets)
                    let removed = loadPurge(store, demo)
                    (store, container) = try launch(name, secrets: secrets)
                    let present = store.servers.contains { $0.id == demoID }
                    let secretKept = secrets.has(KeychainID.auth(for: demoID))
                    return "\\(name):removed=\\(removed),presentAfterRelaunch=\\(present),servers=\\(store.servers.count),secret=\\(secretKept)"
                }
                print(try stray("untouched", edit: { _ in }, secret: nil))
                print(try stray("edited", edit: { $0.hostname = "my.real.host" }, secret: nil))
                print(try stray("tmux", edit: { $0.tmuxEnabled = true }, secret: nil))
                print(try stray("credential", edit: { _ in }, secret: "real-password"))

                // Each credential slot on its own, the other two empty: stored, or on a locked device that cannot say.
                // Either keeps the row; once that slot is empty too, the next launch removes it.
                for (slot, id) in [
                    ("auth", KeychainID.auth(for: demoID)), ("passphrase", KeychainID.authPassphrase(for: demoID)),
                    ("sudo", KeychainID.sudo(for: demoID)),
                ] {
                    for answer in ["present", "unknown"] {
                        let name = "\\(slot)-\\(answer)"
                        let secrets = MemorySecureStore()
                        var (store, container) = try launch(name, secrets: secrets)
                        store.add(demo)
                        try secrets.save(id: id, data: Data("secret".utf8))
                        if answer == "unknown" { secrets.locked = [id] }
                        _ = container
                        (store, container) = try launch(name, secrets: secrets)
                        let removed = loadPurge(store, demo)
                        (store, container) = try launch(name, secrets: secrets)
                        let present = store.server(for: demoID) == demo
                        let kept = secrets.has(id)
                        secrets.locked = []
                        secrets.delete(id: id)
                        let removedWhenEmpty = loadPurge(store, demo)
                        (store, container) = try launch(name, secrets: secrets)
                        print("slot-\\(name):removed=\\(removed),present=\\(present),item=\\(kept),removedWhenEmpty=\\(removedWhenEmpty),servers=\\(store.servers.count)")
                    }
                }

                // Round 2, finding 3: an older build saved the demo row edited into a real password
                // server. After the upgrade: load, Start Demo, Exit, relaunch.
                do {
                    let secrets = MemorySecureStore()
                    var (store, container) = try launch("adopt", secrets: secrets)
                    var real = demo
                    real.hostname = "my.real.host"
                    real.username = "admin"
                    real.authMethod = .password(keychainID: KeychainID.auth(for: demoID))
                    store.add(real)
                    try secrets.save(id: KeychainID.auth(for: demoID), data: Data("real-password".utf8))
                    _ = container
                    (store, container) = try launch("adopt", secrets: secrets)
                    let purged = loadPurge(store, demo)
                    let started = startDemo(store, demo)
                    let unchangedAfterStart = store.server(for: demoID) == real
                    exitDemo(store, demo)
                    (store, container) = try launch("adopt", secrets: secrets)
                    let kept = store.server(for: demoID) == real
                    let password = secrets.has(KeychainID.auth(for: demoID))
                    print("r2f3:purged=\\(purged),started=\\(started),unchanged=\\(unchangedAfterStart),kept=\\(kept),password=\\(password)")
                }

                // Round 2, finding 4: the exact fixture with a stored sudo item, loaded on a locked
                // device (reads fail, deletes work).
                do {
                    let secrets = MemorySecureStore()
                    var (store, container) = try launch("locked", secrets: secrets)
                    store.add(demo)
                    try secrets.save(id: KeychainID.sudo(for: demoID), data: Data("sudo-secret".utf8))
                    _ = container
                    secrets.locked = [
                        KeychainID.auth(for: demoID), KeychainID.authPassphrase(for: demoID), KeychainID.sudo(for: demoID),
                    ]
                    (store, container) = try launch("locked", secrets: secrets)
                    let removed = loadPurge(store, demo)
                    (store, container) = try launch("locked", secrets: secrets)
                    let present = store.servers.contains { $0.id == demoID }
                    print("r2f4:removed=\\(removed),present=\\(present),sudo=\\(secrets.has(KeychainID.sudo(for: demoID)))")
                }
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        dispatchMain()
        """
    }

    static let expected = [
        "exit:started=true,false,false,false,1",
        "untouched:removed=true,presentAfterRelaunch=false,servers=1,secret=false",
        "edited:removed=false,presentAfterRelaunch=true,servers=2,secret=false",
        "tmux:removed=false,presentAfterRelaunch=true,servers=2,secret=false",
        "credential:removed=false,presentAfterRelaunch=true,servers=2,secret=true",
        "slot-auth-present:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "slot-auth-unknown:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "slot-passphrase-present:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "slot-passphrase-unknown:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "slot-sudo-present:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "slot-sudo-unknown:removed=false,present=true,item=true,removedWhenEmpty=true,servers=0",
        "r2f3:purged=false,started=false,unchanged=true,kept=true,password=true",
        "r2f4:removed=false,present=true,sudo=true",
    ]

    static func run(actions: String = DemoModeDisableTests.actions) throws -> [String] {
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
            program: prelude + actions + scenarios(fixture: try demoFixtureExpression()),
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    @Test(.timeLimit(.minutes(5)))
    func onlyTheUntouchedFixtureIsEverRemoved() throws {
        let lines = try Self.run()
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
