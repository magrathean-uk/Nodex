import Foundation
import Testing

/// What the app stores for Shortcuts, and the selection it reads back at the next launch. The runtime part compiles
/// the app's own load and catalogue functions and its selection observer, cut from their source, against a fake
/// row store.
struct ShortcutCatalogueTests {
    private static let intents = "Nodex/App/NodexAppIntents.swift"
    private static let helpers = "Nodex/App/AppViewModel+Helpers.swift"
    private static let viewModel = "Nodex/App/AppViewModel.swift"
    private static let models = "Nodex/Models/Models.swift"
    private static let contentGate = "Nodex/UI/Navigation/ContentGate.swift"
    private static let rootTabs = "Nodex/UI/Navigation/RootTabView.swift"
    private static let servicesView = "Nodex/UI/Screens/Services/ServicesView.swift"
    private static let dockerView = "Nodex/UI/Screens/Docker/DockerView.swift"
    private static let settingsView = "Nodex/UI/Screens/Settings/SettingsView.swift"

    /// The sources these tests look at, each read once. A file that cannot be read fails only the tests that ask
    /// for it.
    private struct Sources {
        private let texts: [String: Result<String, any Error>]

        init(_ paths: [String], read: (String) throws -> String = SourceHarness.text) {
            texts = Dictionary(uniqueKeysWithValues: paths.map { path in (path, Result { try read(path) }) })
        }

        func text(_ path: String) throws -> String {
            try #require(texts[path], "\(path) is not in the snapshot").get()
        }

        func declaration(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path, text: text(path))
        }
    }

    private static let sources = Sources([
        intents, helpers, viewModel, models, contentGate, rootTabs, servicesView, dockerView, settingsView,
    ])

    private static let output: Result<[String], any Error> = Result {
        let types = try [
            "struct NodexShortcutServerCatalogEntry", "struct NodexShortcutServiceCatalogEntry",
            "struct NodexShortcutContainerCatalogEntry", "enum NodexShortcutServerCatalogStore {",
            "enum NodexShortcutServiceCatalogStore {", "enum NodexShortcutContainerCatalogStore {",
        ].map { try sources.declaration($0, in: intents) }
        let members = try [
            "struct SurfaceCatalogPayload", "func updateSystemSurfaceCatalog() {", "func updateServiceShortcutCatalog(",
            "func updateContainerShortcutCatalog(", "func loadServers() {", "func setModelContext(",
        ].map { try sources.declaration($0, in: helpers) }
        let container = try ["var ownedName: String {", "func isMeant(by"]
            .map { try sources.declaration($0, in: models) }
        // What a saved Shortcut resolves to, and the name its route carries.
        let entity = try sources.declaration("struct NodexContainerEntity", in: intents)
        let entityMembers = try ["var routeIdentifier: String {", "init(entry: NodexShortcutContainerCatalogEntry) {"]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: intents, text: entity) }
        let query = try ConnectionLifecycleRuntimeTests.declaration(
            "func entities(for", in: intents, text: sources.declaration("struct NodexContainerQuery", in: intents))
        let selection = try sources.declaration("var selectedServerID: UUID? {", in: viewModel)
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/NodexSystemSurfaceStore.swift"],
            program: prelude(selection: selection)
                + "\nextension DockerContainer {\n" + container.joined(separator: "\n") + "\n}\n"
                + "struct NodexContainerEntity {\n" + entityFields + entityMembers.joined(separator: "\n") + "\n}\n"
                + "struct NodexContainerQuery {\n" + query + "\n}\n"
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

    /// The stored copy stays in place here, so a store that keeps the first list it got fails.
    @Test(.timeLimit(.minutes(5)))
    func aChangedListReplacesTheStoredOneOfItsServerOnly() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("stored-before lab-1=[nginx.service, ssh.service] lab-2=[db.service]"), "\(lines)")
        #expect(lines.contains("replaced announced=1 lab-1=[cron.service, nginx.service] lab-2=[db.service]"), "\(lines)")
        #expect(
            lines.contains("replaced-after-relaunch announced=0 lab-1=[cron.service, nginx.service] lab-2=[db.service]"),
            "\(lines)")
    }

    /// With Podman root and the login user can each run a container of the same name.
    @Test(.timeLimit(.minutes(5)))
    func aShortcutNamesTheOwnerOfAContainer() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("saved-identities=2"))
        #expect(lines.contains("aaaa1111 by-name=[true, false] by-id=true none=false"), "\(lines)")
        #expect(lines.contains("bbbb2222 by-name=[false, true] by-id=true none=false"), "\(lines)")
    }

    /// The twin server has the same name and a container with the same name and runtime ID, as a cloned machine has.
    @Test(.timeLimit(.minutes(5)))
    func aSavedContainerStaysTheSameAfterRecreationAndOnItsServer() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("twin-identities=3"), "\(lines)")
        #expect(lines.contains("recreated runtime-ids-changed=true identities-kept=true"), "\(lines)")
        for label in ["own", "root", "twin"] {
            #expect(lines.contains("\(label) before by-saved=true by-legacy=true"), "\(lines)")
            #expect(lines.contains("\(label) after by-saved=true by-legacy=true"), "\(lines)")
        }
    }

    /// The parts of a split file stay in their order, and a declaration that is gone is still an error.
    @Test func theSnapshotReadsEachFileOnce() throws {
        var reads: [String] = []
        let sources = Sources([Self.intents, Self.helpers]) { path in
            reads.append(path)
            return try SourceHarness.text(path)
        }
        for (start, path) in [
            ("struct NodexServiceQuery", Self.intents), ("struct NodexContainerQuery", Self.intents),
            ("func loadServers() {", Self.helpers), ("func updateSystemSurfaceCatalog() {", Self.helpers),
        ] {
            #expect(try sources.declaration(start, in: path) == ConnectionLifecycleRuntimeTests.declaration(start, in: path))
        }
        #expect(try sources.text(Self.helpers) == SourceHarness.text(Self.helpers))
        #expect(throws: SourceHarnessError.self) { try sources.declaration("func noSuchFunction()", in: Self.helpers) }
        #expect(reads == [Self.intents, Self.helpers])
    }

    /// A placeholder counts as the user's choice, so the system would never ask for a server, service or container.
    @Test func noIntentStartsWithAnInventedTarget() throws {
        let code = SourceScan.stripCommentsAndStrings(try Self.sources.text(Self.intents))
        #expect(!code.contains("UUID()"))
        let services = try Self.sources.declaration("struct NodexServiceQuery", in: Self.intents)
        let containers = try Self.sources.declaration("struct NodexContainerQuery", in: Self.intents)
        #expect(!services.contains("func defaultResult()") && !containers.contains("func defaultResult()"))
    }

    /// The stored list can be days old, and the address needs no place outside the app.
    @Test func entitiesShowNeitherAnOldStateNorAnAddress() throws {
        for name in ["struct NodexServerEntity", "struct NodexServiceEntity", "struct NodexContainerEntity"] {
            let entity = try Self.sources.declaration(name, in: Self.intents)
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
        let gate = try Self.sources.text(Self.contentGate)
        #expect(gate.contains("NodexAppShortcuts.phraseNamesDidChange()"))
    }

    /// A route whose target cannot be opened is dropped with a reason; one that stayed would open by itself later.
    @Test func aRouteWithoutItsTargetIsDroppedAndExplained() throws {
        for (path, name, route) in [
            (Self.servicesView, "func consumePendingServiceRoute()", "pendingServiceRoute"),
            (Self.dockerView, "func consumePendingContainerRoute()", "pendingContainerRoute"),
        ] {
            let body = try Self.sources.declaration(name, in: path)
            #expect(body.components(separatedBy: "viewModel.\(route) = nil").count == 4, "\(path)")
            #expect(body.contains("viewModel.explainUnopenedRoute("), "\(path)")
        }
        let root = try Self.sources.text(Self.rootTabs)
        #expect(root.contains("finishIntentRoute(route, target: await viewModel.routeTarget(for: route))"))
    }

    /// The same Shortcut run twice is two runs: an equal route would leave the first result on screen.
    @Test func aToolRouteIsNewForEachRun() throws {
        let route = try Self.sources.declaration("struct SettingsToolRoute", in: Self.viewModel)
        #expect(route.contains("let id = UUID()"))
        #expect(try Self.sources.text(Self.settingsView).contains(".id(route.id)"))
    }

    private static func function(_ start: String, of type: String) throws -> String {
        let text = try sources.declaration(type, in: intents)
        let from = try #require(text.range(of: start))
        let end = try #require(text.range(of: "\n    }\n", range: from.upperBound..<text.endIndex))
        return String(text[from.lowerBound..<end.upperBound])
    }

    /// The stored fields of the entity. The app's type also conforms to AppEntity, which needs App Intents.
    private static let entityFields = """
            var id: String
            var serverID: UUID
            var serverDisplayName: String
            var serverGroupName: String?
            var containerID: String
            var containerName: String
            var image: String
            var composeProject: String?
            var podName: String?

        """

    /// `selection` is the app's declaration of the selected server with its observer.
    private static func prelude(selection: String) -> String { #"""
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
        \#(selection)
        var surfaceCatalogGate = PublishGate<SurfaceCatalogPayload>()
        var serviceCatalogGates: [UUID: PublishGate<[NodexShortcutServiceCatalogEntry]>] = [:]
        var containerCatalogGates: [UUID: PublishGate<[NodexShortcutContainerCatalogEntry]>] = [:]
        init(servers: [HostConfig]) { serverStore = FakeServerStore(servers) }
        var selectedName: String { servers.first { $0.id == selectedServerID }?.displayName ?? "none" }
    }
    """# }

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

    /// Gives the server a list over the stored copy and returns how often the system was told.
    func replaceServices(_ names: [String], of server: HostConfig, in model: AppViewModel) -> Int {
        NodexAppShortcuts.announced = 0
        model.updateServiceShortcutCatalog(for: server.id, services: names.map { ServiceInfo(name: $0) })
        return NodexAppShortcuts.announced
    }
    func storedServices() -> String {
        [first, second].map { server in
            let units = NodexShortcutServiceCatalogStore.loadServices()
                .filter { $0.serverID == server.id }.map(\.unitName).sorted()
            return "\(server.displayName)=[\(units.joined(separator: ", "))]"
        }.joined(separator: " ")
    }
    _ = replaceServices(["db.service"], of: second, in: later)
    print("stored-before \(storedServices())")
    // One unit left and one is new, so a list that was only extended shows as well.
    let changedList = ["cron.service", "nginx.service"]
    print("replaced announced=\(replaceServices(changedList, of: first, in: later)) \(storedServices())")
    let afterChange = launch([first, second])
    print("replaced-after-relaunch announced=\(replaceServices(changedList, of: first, in: afterChange)) \(storedServices())")

    let own = DockerContainer(id: "aaaa1111", name: "web")
    let roots = DockerContainer(id: "bbbb2222", name: "web", runsAsRoot: true)
    later.updateContainerShortcutCatalog(for: first.id, containers: [own, roots])
    let saved = NodexShortcutContainerCatalogStore.loadContainers()
    print("saved-identities=\(Set(saved.map(\.savedIdentifier)).count)")
    for container in [own, roots] {
        let meant = saved.map { container.isMeant(by: $0.containerName) }
        print("\(container.id) by-name=\(meant) by-id=\(container.isMeant(by: container.id)) none=\(container.isMeant(by: nil))")
    }

    typealias Fixture = (label: String, server: HostConfig, container: DockerContainer)
    func catalogueID(_ fixture: Fixture) -> String {
        NodexShortcutContainerCatalogEntry.makeID(serverID: fixture.server.id, containerID: fixture.container.id)
    }
    /// The identity that the catalogue saves for each fixture now.
    func savedIdentities(_ fixtures: [Fixture]) -> [String] {
        let entries = NodexShortcutContainerCatalogStore.loadContainers()
        return fixtures.map { fixture in entries.first { $0.id == catalogueID(fixture) }?.savedIdentifier ?? "missing" }
    }
    /// Whether an identifier leads to this container on this server, and its route names it in the live list.
    func resolves(_ identifier: String, to fixture: Fixture) async throws -> Bool {
        guard let entity = try await NodexContainerQuery().entities(for: [identifier]).first else { return false }
        return entity.id == identifier && entity.serverID == fixture.server.id
            && entity.containerID == fixture.container.id && fixture.container.isMeant(by: entity.routeIdentifier)
    }
    func report(_ fixtures: [Fixture], saved: [String], _ moment: String) async throws {
        for (fixture, identity) in zip(fixtures, saved) {
            let bySaved = try await resolves(identity, to: fixture)
            let byLegacy = try await resolves(catalogueID(fixture), to: fixture)
            print("\(fixture.label) \(moment) by-saved=\(bySaved) by-legacy=\(byLegacy)")
        }
    }
    func publish(_ fixtures: [Fixture], in model: AppViewModel) {
        for server in model.servers {
            model.updateContainerShortcutCatalog(
                for: server.id, containers: fixtures.filter { $0.server.id == server.id }.map(\.container))
        }
    }
    func fixtures(own: String, root: String, twin: String) -> [Fixture] {
        [
            ("own", first, DockerContainer(id: own, name: "web")),
            ("root", first, DockerContainer(id: root, name: "web", runsAsRoot: true)),
            ("twin", twinServer, DockerContainer(id: twin, name: "web")),
        ]
    }
    let twinServer = HostConfig(displayName: first.displayName)
    let twins = launch([first, twinServer])
    let original = fixtures(own: "aaaa1111", root: "bbbb2222", twin: "aaaa1111")
    publish(original, in: twins)
    let identities = savedIdentities(original)
    print("twin-identities=\(Set(identities).subtracting(["missing"]).count)")
    try await report(original, saved: identities, "before")
    let recreated = fixtures(own: "cccc3333", root: "dddd4444", twin: "cccc3333")
    publish(recreated, in: twins)
    let idsChanged = zip(original, recreated).allSatisfy { catalogueID($0) != catalogueID($1) }
    print("recreated runtime-ids-changed=\(idsChanged) identities-kept=\(savedIdentities(recreated) == identities)")
    try await report(recreated, saved: identities, "after")
    clearStoredCatalogue()
    """#
}
