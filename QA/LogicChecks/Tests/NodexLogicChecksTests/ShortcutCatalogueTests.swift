import Foundation
import Testing

/// What the app stores for Shortcuts, and the selection it reads back at the next launch. The runtime part compiles
/// the app's own load and catalogue functions, cut from their source, against a fake row store.
struct ShortcutCatalogueTests {
    private static let intents = "Nodex/App/NodexAppIntents.swift"
    private static let helpers = "Nodex/App/AppViewModel+Helpers.swift"

    private static let output: Result<[String], any Error> = Result {
        let types = try [
            "struct NodexShortcutServerCatalogEntry", "struct NodexShortcutServiceCatalogEntry",
            "struct NodexShortcutContainerCatalogEntry", "enum NodexShortcutServerCatalogStore {",
            "enum NodexShortcutServiceCatalogStore {", "enum NodexShortcutContainerCatalogStore {",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: intents) }
        let members = try [
            "struct SurfaceCatalogPayload", "func updateSystemSurfaceCatalog() {", "func updateServiceShortcutCatalog(",
            "func updateContainerShortcutCatalog(", "func loadServers() {", "func setModelContext(",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: helpers) }
        let container = try ["var ownedName: String {", "func isMeant(by"]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/NodexSystemSurfaceStore.swift"],
            program: prelude + "\nextension DockerContainer {\n" + container.joined(separator: "\n") + "\n}\n"
                + types.joined(separator: "\n\n") + "\n\nextension AppViewModel {\n"
                + members.joined(separator: "\n\n") + "\n}\n" + scenarios,
            linkNodexCore: true)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The stored selection comes from the last publication, so a launch must not publish one without it.
    @Test(.timeLimit(.minutes(5)))
    func relaunchReturnsToTheServerThatWasSelected() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("first-launch=lab-1"))
        #expect(lines.contains("relaunch=lab-2"))
        #expect(lines.contains("relaunch-after-deletion=lab-1"))
    }

    /// Each announcement makes the system read the names of the Shortcuts again.
    @Test(.timeLimit(.minutes(5)))
    func aLaunchAnnouncesOnceAndLaterSelectionsAreStillPublished() throws {
        let lines = try Self.output.get()
        for line in [
            "launch restored announced=1 stored=lab-2", "launch deleted announced=1 stored=lab-1",
            "launch empty announced=1 stored=none", "launch old-demo announced=1 stored=lab-1",
            "selected-later announced=1 stored=lab-1",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func onlyAChangedListIsWrittenAndAnnounced() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("first-listing written=true announced=1"))
        #expect(lines.contains("same-listing written=false announced=0"))
        #expect(lines.contains("changed-listing written=true announced=1"))
        #expect(lines.contains("stored-listing-after-relaunch announced=0"))
    }

    /// With Podman root and the login user can each run a container of the same name.
    @Test(.timeLimit(.minutes(5)))
    func aShortcutNamesTheOwnerOfAContainer() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("saved-identities=2"))
        #expect(lines.contains("aaaa1111 by-name=[true, false] by-id=true none=false"), "\(lines)")
        #expect(lines.contains("bbbb2222 by-name=[false, true] by-id=true none=false"), "\(lines)")
    }

    /// A placeholder counts as the user's choice, so the system would never ask for a server, service or container.
    @Test func noIntentStartsWithAnInventedTarget() throws {
        let code = SourceScan.stripCommentsAndStrings(try SourceHarness.text(Self.intents))
        #expect(!code.contains("UUID()"))
        let services = try ConnectionLifecycleRuntimeTests.declaration("struct NodexServiceQuery", in: Self.intents)
        let containers = try ConnectionLifecycleRuntimeTests.declaration("struct NodexContainerQuery", in: Self.intents)
        #expect(!services.contains("func defaultResult()") && !containers.contains("func defaultResult()"))
    }

    /// The stored list can be days old, and the address needs no place outside the app.
    @Test func entitiesShowNeitherAnOldStateNorAnAddress() throws {
        for name in ["struct NodexServerEntity", "struct NodexServiceEntity", "struct NodexContainerEntity"] {
            let entity = try ConnectionLifecycleRuntimeTests.declaration(name, in: Self.intents)
            for field in ["hostname", "activeState", "isFailed", "isRunning", "status"] {
                #expect(!entity.contains(field), "\(name) \(field)")
            }
        }
    }

    @Test func appLockHidesTheNamesButSavedShortcutsStillResolve() throws {
        for name in ["struct NodexServerQuery", "struct NodexServiceQuery", "struct NodexContainerQuery"] {
            for function in ["func entities(matching", "func suggestedEntities()"] {
                #expect(try Self.function(function, of: name).contains("guard NodexShortcutListing.isAllowed else { return [] }"))
            }
            #expect(!(try Self.function("func entities(for", of: name).contains("NodexShortcutListing")))
        }
        let gate = try SourceHarness.text("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("NodexAppShortcuts.phraseNamesDidChange()"))
    }

    /// A route whose target cannot be opened is dropped with a reason; one that stayed would open by itself later.
    @Test func aRouteWithoutItsTargetIsDroppedAndExplained() throws {
        for (path, name, route) in [
            ("Nodex/UI/Screens/Services/ServicesView.swift", "func consumePendingServiceRoute()", "pendingServiceRoute"),
            ("Nodex/UI/Screens/Docker/DockerView.swift", "func consumePendingContainerRoute()", "pendingContainerRoute"),
        ] {
            let body = try ConnectionLifecycleRuntimeTests.declaration(name, in: path)
            #expect(body.components(separatedBy: "viewModel.\(route) = nil").count == 4, "\(path)")
            #expect(body.contains("viewModel.explainUnopenedRoute("), "\(path)")
        }
        let root = try SourceHarness.text("Nodex/UI/Navigation/RootTabView.swift")
        #expect(root.contains("finishIntentRoute(route, target: await viewModel.routeTarget(for: route))"))
    }

    /// The same Shortcut run twice is two runs: an equal route would leave the first result on screen.
    @Test func aToolRouteIsNewForEachRun() throws {
        let route = try ConnectionLifecycleRuntimeTests.declaration(
            "struct SettingsToolRoute", in: "Nodex/App/AppViewModel.swift")
        #expect(route.contains("let id = UUID()"))
        #expect(try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsView.swift").contains(".id(route.id)"))
    }

    private static func function(_ start: String, of type: String) throws -> String {
        let text = try ConnectionLifecycleRuntimeTests.declaration(type, in: intents)
        let from = try #require(text.range(of: start))
        let end = try #require(text.range(of: "\n    }\n", range: from.upperBound..<text.endIndex))
        return String(text[from.lowerBound..<end.upperBound])
    }

    private static let prelude = #"""
    import Foundation
    import NodexCore

    struct ServerCapabilities: Equatable { var hasDocker = false }
    struct HostConfig: Equatable {
        var id = UUID()
        var displayName: String
        var groupName: String? = nil
        var hostname = "lab.example.com"
        var tags: [String] = []
        var capabilities: ServerCapabilities? = nil
    }
    struct ServiceInfo {
        var name: String
        var description = "Service"
    }
    struct DockerContainer {
        var id: String
        var shortID: String { String(id.prefix(4)) }
        var name: String
        var runsAsRoot = false
        var image = "image"
        var composeProject: String? = nil
        var podName: String? = nil
    }
    struct ModelContext {}
    final class MetricsStore {}

    final class FakeServerStore {
        var servers: [HostConfig]
        let favoriteServerIDs: Set<UUID> = []
        let loadFailed = false
        init(_ servers: [HostConfig]) { self.servers = servers }
        func setModelContext(_ context: ModelContext) {}
        func load() {}
        func server(for id: UUID) -> HostConfig? { servers.first { $0.id == id } }
        func removeUntouchedFixture(_ fixture: HostConfig, metricsStore: MetricsStore) -> Bool {
            guard servers.contains(fixture) else { return false }
            servers.removeAll { $0 == fixture }
            return true
        }
    }

    enum NodexAppShortcuts {
        static var announced = 0
        static func phraseNamesDidChange() { announced += 1 }
    }

    /// The stored state AppViewModel.swift declares.
    final class AppViewModel {
        static let demoServerConfig = HostConfig(displayName: "Demo Server")
        let serverStore: FakeServerStore
        let metricsStore = MetricsStore()
        var modelContext: ModelContext?
        var servers: [HostConfig] = []
        var favoriteServerIDs: Set<UUID> = []
        var serversLoadFailed = false
        var isDemoMode = false
        var selectedServerID: UUID? {
            didSet { if selectedServerID != oldValue { updateSystemSurfaceCatalog() } }
        }
        var surfaceCatalogGate = PublishGate<SurfaceCatalogPayload>()
        var serviceCatalogGates: [UUID: PublishGate<[NodexShortcutServiceCatalogEntry]>] = [:]
        var containerCatalogGates: [UUID: PublishGate<[NodexShortcutContainerCatalogEntry]>] = [:]
        init(servers: [HostConfig]) { serverStore = FakeServerStore(servers) }
        var selectedName: String { servers.first { $0.id == selectedServerID }?.displayName ?? "none" }
    }
    """#

    private static let scenarios = #"""

    func clearStoredCatalogue() {
        for key in [
            NodexSystemSurfaceStorage.serversKey, NodexSystemSurfaceStorage.selectedServerIDKey,
            NodexSystemSurfaceStorage.servicesKey, NodexSystemSurfaceStorage.containersKey,
            NodexSystemSurfaceStorage.shortcutsCatalogKey,
        ] {
            NodexSystemSurfaceStorage.defaults.removeObject(forKey: key)
        }
    }
    func launch(_ servers: [HostConfig]) -> AppViewModel {
        let model = AppViewModel(servers: servers)
        model.setModelContext(ModelContext())
        return model
    }

    clearStoredCatalogue()
    let first = HostConfig(displayName: "lab-1")
    let second = HostConfig(displayName: "lab-2")
    let firstLaunch = launch([first, second])
    print("first-launch=\(firstLaunch.selectedName)")
    firstLaunch.selectedServerID = second.id
    let relaunch = launch([first, second])
    print("relaunch=\(relaunch.selectedName)")
    print("relaunch-after-deletion=\(launch([first]).selectedName)")

    // How often a launch tells the system, and the selection that it stores for the next one.
    func countLaunch(_ label: String, _ servers: [HostConfig], selected: HostConfig, before: UUID? = nil) -> AppViewModel {
        NodexSystemSurfaceStorage.defaults.set(selected.id.uuidString, forKey: NodexSystemSurfaceStorage.selectedServerIDKey)
        let model = AppViewModel(servers: servers)
        if let before { model.selectedServerID = before }
        NodexAppShortcuts.announced = 0
        model.setModelContext(ModelContext())
        showStored("launch \(label)", servers)
        return model
    }
    func showStored(_ label: String, _ servers: [HostConfig]) {
        let stored = NodexShortcutServerCatalogStore.selectedServerID()
        let name = servers.first { $0.id == stored }?.displayName ?? "none"
        print("\(label) announced=\(NodexAppShortcuts.announced) stored=\(name)")
    }
    let restored = countLaunch("restored", [first, second], selected: second)
    NodexAppShortcuts.announced = 0
    restored.selectedServerID = first.id
    showStored("selected-later", [first, second])
    _ = countLaunch("deleted", [first], selected: second)
    _ = countLaunch("empty", [], selected: second)
    // An older build left its demo server saved and selected.
    let demo = AppViewModel.demoServerConfig
    _ = countLaunch("old-demo", [demo, first], selected: first, before: demo.id)

    /// Whether the listing reached the store, whose copy is removed first, and how often the system was told.
    func list(_ names: [String], in model: AppViewModel, _ label: String) {
        NodexSystemSurfaceStorage.defaults.removeObject(forKey: NodexSystemSurfaceStorage.servicesKey)
        NodexAppShortcuts.announced = 0
        model.updateServiceShortcutCatalog(for: first.id, services: names.map { ServiceInfo(name: $0) })
        let written = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.servicesKey) != nil
        print("\(label) written=\(written) announced=\(NodexAppShortcuts.announced)")
    }
    list(["nginx.service"], in: relaunch, "first-listing")
    list(["nginx.service"], in: relaunch, "same-listing")
    list(["nginx.service", "ssh.service"], in: relaunch, "changed-listing")
    let later = launch([first, second])
    NodexAppShortcuts.announced = 0
    later.updateServiceShortcutCatalog(
        for: first.id, services: ["nginx.service", "ssh.service"].map { ServiceInfo(name: $0) })
    print("stored-listing-after-relaunch announced=\(NodexAppShortcuts.announced)")

    let own = DockerContainer(id: "aaaa1111", name: "web")
    let roots = DockerContainer(id: "bbbb2222", name: "web", runsAsRoot: true)
    later.updateContainerShortcutCatalog(for: first.id, containers: [own, roots])
    let saved = NodexShortcutContainerCatalogStore.loadContainers()
    print("saved-identities=\(Set(saved.map(\.savedIdentifier)).count)")
    for container in [own, roots] {
        let meant = saved.map { container.isMeant(by: $0.containerName) }
        print("\(container.id) by-name=\(meant) by-id=\(container.isMeant(by: container.id)) none=\(container.isMeant(by: nil))")
    }
    clearStoredCatalogue()
    """#
}
