import AppIntents
import Foundation
import NodexCore

struct NodexShortcutServerCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var displayName: String
    var groupName: String?
    var hostname: String
    var tags: [String]
    var hasDocker: Bool
    var isFavorite: Bool
}

/// It holds no state: the list can be days old when someone picks from it, so "active" there would be a guess.
struct NodexShortcutServiceCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var unitName: String
    var unitDescription: String

    static func makeID(serverID: UUID, unitName: String) -> String {
        "\(serverID.uuidString)::\(unitName)"
    }
}

/// It holds no state, for the same reason as a service entry.
struct NodexShortcutContainerCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var containerID: String
    var containerName: String
    var image: String
    var composeProject: String?
    var podName: String?

    static func makeID(serverID: UUID, containerID: String) -> String {
        "\(serverID.uuidString)::\(containerID)"
    }

    /// The identity a Shortcut saves: a recreated container keeps its name but gets a new ID. Container names
    /// hold no colon, so this never equals an identifier from `makeID`.
    var savedIdentifier: String {
        containerName.isEmpty ? id : "\(serverID.uuidString)::name::\(containerName)"
    }
}

struct NodexIntentRoute: Codable, Equatable {
    var tabIdentifier: String
    var serverID: UUID?
    var serviceID: String?
    var containerID: String?
    var serviceActionIdentifier: String?
    var containerActionIdentifier: String?
    var shouldConnect: Bool
    var shouldRefresh: Bool
    var settingsToolIdentifier: String?
    var settingsToolAutoRun: Bool
    var includeDockerInSupportBundle: Bool
    /// Set when the route comes from opening a background-alert notification (issue #35).
    var alertFindingID: String? = nil
}

/// The one route that waits to be opened. Shortcuts, notifications and the widget write it, on any thread.
enum NodexIntentRouteStore {
    /// Held from reading the slot to emptying it, so that taking one route never removes a newer one. Recursive,
    /// because UserDefaults reports a change before the write returns, and the tab shell then takes the route.
    private static let lock = NSRecursiveLock()

    static func queue(_ route: NodexIntentRoute) {
        guard let data = try? JSONEncoder().encode(route) else { return }
        lock.withLock {
            NodexSystemSurfaceStorage.defaults.set(data, forKey: AppViewModel.userDefaultsIntentRouteKey)
        }
    }

    static var hasPending: Bool {
        NodexSystemSurfaceStorage.defaults.data(forKey: AppViewModel.userDefaultsIntentRouteKey) != nil
    }

    static func consume() -> NodexIntentRoute? {
        lock.withLock {
            let route = pending()
            if route != nil { empty() }
            return route
        }
    }

    /// Drops a route that can act on a server. An opened alert only shows its server and finding, so it stays.
    static func dropAction() {
        lock.withLock {
            if let route = pending(), route.alertFindingID == nil { empty() }
        }
    }

    private static func pending() -> NodexIntentRoute? {
        NodexSystemSurfaceStorage.defaults.data(forKey: AppViewModel.userDefaultsIntentRouteKey)
            .flatMap { try? JSONDecoder().decode(NodexIntentRoute.self, from: $0) }
    }

    private static func empty() {
        NodexSystemSurfaceStorage.defaults.removeObject(forKey: AppViewModel.userDefaultsIntentRouteKey)
    }
}

/// The order in which Shortcuts lists services and containers: by server, then by name, both without case. The
/// identifier settles what is left, so the same entries always come in the same order.
enum NodexShortcutCatalogOrder {
    typealias Key = (server: String, name: String, id: String)

    static func precedes(_ lhs: Key, _ rhs: Key) -> Bool {
        for (left, right) in [(lhs.server, rhs.server), (lhs.name, rhs.name)] {
            let order = left.localizedCaseInsensitiveCompare(right)
            if order != .orderedSame { return order == .orderedAscending }
        }
        return lhs.id < rhs.id
    }
}

enum NodexShortcutServerCatalogStore {
    static func save(
        servers: [NodexShortcutServerCatalogEntry],
        selectedServerID: UUID?
    ) {
        if let data = try? JSONEncoder().encode(servers) {
            NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.serversKey)
        }
        NodexSystemSurfaceStorage.defaults.set(
            selectedServerID?.uuidString,
            forKey: NodexSystemSurfaceStorage.selectedServerIDKey
        )
    }

    static func loadServers() -> [NodexShortcutServerCatalogEntry] {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.serversKey),
            let servers = try? JSONDecoder().decode([NodexShortcutServerCatalogEntry].self, from: data)
        else {
            return []
        }
        return servers
    }

    static func selectedServerID() -> UUID? {
        guard
            let rawValue = NodexSystemSurfaceStorage.defaults.string(
                forKey: NodexSystemSurfaceStorage.selectedServerIDKey
            )
        else {
            return nil
        }
        return UUID(uuidString: rawValue)
    }
}

enum NodexShortcutServiceCatalogStore {
    /// True when the stored list changed. An unchanged one writes nothing.
    static func saveServices(_ services: [NodexShortcutServiceCatalogEntry], for serverID: UUID) -> Bool {
        var catalog = loadCatalog()
        guard (catalog[serverID] ?? []) != services else { return false }
        catalog[serverID] = services
        saveCatalog(catalog)
        return true
    }

    static func loadServices() -> [NodexShortcutServiceCatalogEntry] {
        let validServerIDs = Set(NodexShortcutServerCatalogStore.loadServers().map(\.id))
        return loadCatalog()
            .filter { validServerIDs.contains($0.key) }
            .values
            .flatMap { $0 }
    }

    static func removeServices(for serverID: UUID) {
        var catalog = loadCatalog()
        catalog.removeValue(forKey: serverID)
        saveCatalog(catalog)
    }

    private static func loadCatalog() -> [UUID: [NodexShortcutServiceCatalogEntry]] {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.servicesKey),
            let services = try? JSONDecoder().decode([UUID: [NodexShortcutServiceCatalogEntry]].self, from: data)
        else {
            return [:]
        }
        return services
    }

    private static func saveCatalog(_ catalog: [UUID: [NodexShortcutServiceCatalogEntry]]) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.servicesKey)
    }
}

enum NodexShortcutContainerCatalogStore {
    /// True when the stored list changed. An unchanged one writes nothing.
    static func saveContainers(_ containers: [NodexShortcutContainerCatalogEntry], for serverID: UUID) -> Bool {
        var catalog = loadCatalog()
        guard (catalog[serverID] ?? []) != containers else { return false }
        catalog[serverID] = containers
        saveCatalog(catalog)
        return true
    }

    static func loadContainers() -> [NodexShortcutContainerCatalogEntry] {
        let validServerIDs = Set(NodexShortcutServerCatalogStore.loadServers().map(\.id))
        return loadCatalog()
            .filter { validServerIDs.contains($0.key) }
            .values
            .flatMap { $0 }
    }

    static func removeContainers(for serverID: UUID) {
        var catalog = loadCatalog()
        catalog.removeValue(forKey: serverID)
        saveCatalog(catalog)
    }

    private static func loadCatalog() -> [UUID: [NodexShortcutContainerCatalogEntry]] {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.containersKey),
            let containers = try? JSONDecoder().decode([UUID: [NodexShortcutContainerCatalogEntry]].self, from: data)
        else {
            return [:]
        }
        return containers
    }

    private static func saveCatalog(_ catalog: [UUID: [NodexShortcutContainerCatalogEntry]]) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.containersKey)
    }
}

/// What Shortcuts and Siri may list. With App Lock on that is nothing, because anyone holding the unlocked phone could
/// read the names there without passing the lock. A saved Shortcut still finds its target through `entities(for:)`.
enum NodexShortcutListing {
    static var isAllowed: Bool {
        !NodexSystemSurfaceStorage.defaults.bool(forKey: "com.nodex.appLock.enabled")
    }
}

enum NodexTabIntentValue: String, AppEnum {
    case overview
    case network
    case services
    case docker
    case settings

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Nodex Tab"

    static var caseDisplayRepresentations: [NodexTabIntentValue: DisplayRepresentation] {
        [
            .overview: "Overview",
            .network: "Network",
            .services: "Services",
            .docker: "Containers",
            .settings: "Settings",
        ]
    }

    var rootTab: RootTab {
        switch self {
        case .overview:
            return .overview
        case .network:
            return .network
        case .services:
            return .services
        case .docker:
            return .docker
        case .settings:
            return .settings
        }
    }
}

enum NodexServiceShortcutActionValue: String, AppEnum {
    case start
    case stop
    case restart
    case enable
    case disable

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Service Action"

    static var caseDisplayRepresentations: [NodexServiceShortcutActionValue: DisplayRepresentation] {
        [
            .start: "Start",
            .stop: "Stop",
            .restart: "Restart",
            .enable: "Enable",
            .disable: "Disable",
        ]
    }
}

enum NodexContainerShortcutActionValue: String, AppEnum {
    case start
    case stop
    case restart

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Container Action"

    static var caseDisplayRepresentations: [NodexContainerShortcutActionValue: DisplayRepresentation] {
        [
            .start: "Start",
            .stop: "Stop",
            .restart: "Restart",
        ]
    }
}

struct NodexServerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Server"
    static let defaultQuery = NodexServerQuery()

    var id: UUID
    var displayName: String
    var groupName: String?
    var tags: [String]
    var hasDocker: Bool
    var isFavorite: Bool

    var displayRepresentation: DisplayRepresentation {
        // The address stays out: Shortcuts shows this outside the app.
        let subtitle = groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return DisplayRepresentation(
            title: "\(displayName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: hasDocker ? "shippingbox.fill" : "server.rack")
        )
    }

    init(entry: NodexShortcutServerCatalogEntry) {
        self.id = entry.id
        self.displayName = entry.displayName
        self.groupName = entry.groupName
        self.tags = entry.tags
        self.hasDocker = entry.hasDocker
        self.isFavorite = entry.isFavorite
    }
}

struct NodexServerQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [NodexServerEntity] {
        let servers = NodexShortcutServerCatalogStore.loadServers()
        return identifiers.compactMap { identifier in
            servers.first(where: { $0.id == identifier }).map(NodexServerEntity.init(entry:))
        }
    }

    func entities(matching string: String) async throws -> [NodexServerEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return try await suggestedEntities() }
        return NodexShortcutServerCatalogStore.loadServers()
            .filter { server in
                server.displayName.lowercased().contains(query)
                    || server.hostname.lowercased().contains(query)
                    || (server.groupName?.lowercased().contains(query) == true)
                    || server.tags.contains(where: { $0.lowercased().contains(query) })
            }
            .sorted(by: catalogSort)
            .map(NodexServerEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [NodexServerEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        return NodexShortcutServerCatalogStore.loadServers()
            .sorted(by: catalogSort)
            .map(NodexServerEntity.init(entry:))
    }

    func defaultResult() async -> NodexServerEntity? {
        guard NodexShortcutListing.isAllowed else { return nil }
        let servers = NodexShortcutServerCatalogStore.loadServers()
        if let selectedServerID = NodexShortcutServerCatalogStore.selectedServerID(),
           let selected = servers.first(where: { $0.id == selectedServerID }) {
            return NodexServerEntity(entry: selected)
        }
        return servers.sorted(by: catalogSort).first.map(NodexServerEntity.init(entry:))
    }

    private func catalogSort(
        _ lhs: NodexShortcutServerCatalogEntry,
        _ rhs: NodexShortcutServerCatalogEntry
    ) -> Bool {
        if lhs.isFavorite != rhs.isFavorite {
            return lhs.isFavorite && !rhs.isFavorite
        }

        let leftGroup = lhs.groupName ?? ""
        let rightGroup = rhs.groupName ?? ""
        if leftGroup != rightGroup {
            if leftGroup.isEmpty { return false }
            if rightGroup.isEmpty { return true }
            let groupOrder = leftGroup.localizedCaseInsensitiveCompare(rightGroup)
            if groupOrder != .orderedSame {
                return groupOrder == .orderedAscending
            }
        }

        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }
}

struct NodexServiceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Service"
    static let defaultQuery = NodexServiceQuery()

    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var unitName: String
    var unitDescription: String

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [
            serverDisplayName,
            serverGroupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")

        return DisplayRepresentation(
            title: "\(unitName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: "gearshape.2.fill")
        )
    }

    init(entry: NodexShortcutServiceCatalogEntry) {
        self.id = entry.id
        self.serverID = entry.serverID
        self.serverDisplayName = entry.serverDisplayName
        self.serverGroupName = entry.serverGroupName
        self.unitName = entry.unitName
        self.unitDescription = entry.unitDescription
    }
}

struct NodexServiceQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [NodexServiceEntity] {
        let services = NodexShortcutServiceCatalogStore.loadServices()
        return identifiers.compactMap { identifier in
            services.first(where: { $0.id == identifier }).map(NodexServiceEntity.init(entry:))
        }
    }

    func entities(matching string: String) async throws -> [NodexServiceEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return try await suggestedEntities() }
        return NodexShortcutServiceCatalogStore.loadServices()
            .filter { service in
                service.unitName.lowercased().contains(query)
                    || service.unitDescription.lowercased().contains(query)
                    || service.serverDisplayName.lowercased().contains(query)
                    || (service.serverGroupName?.lowercased().contains(query) == true)
            }
            .sorted(by: serviceCatalogSort)
            .map(NodexServiceEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [NodexServiceEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        return NodexShortcutServiceCatalogStore.loadServices()
            .sorted(by: serviceCatalogSort)
            .map(NodexServiceEntity.init(entry:))
    }

    private func serviceCatalogSort(
        _ lhs: NodexShortcutServiceCatalogEntry,
        _ rhs: NodexShortcutServiceCatalogEntry
    ) -> Bool {
        NodexShortcutCatalogOrder.precedes(
            (lhs.serverDisplayName, lhs.unitName, lhs.id), (rhs.serverDisplayName, rhs.unitName, rhs.id))
    }
}

struct NodexContainerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Container"
    static let defaultQuery = NodexContainerQuery()

    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var containerID: String
    var containerName: String
    var image: String
    var composeProject: String?
    var podName: String?

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [
            serverDisplayName,
            composeProject?.trimmingCharacters(in: .whitespacesAndNewlines),
            podName?.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")

        return DisplayRepresentation(
            title: "\(containerName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: "shippingbox.fill")
        )
    }

    /// What a route names the container by: the name, matched against the live list when the route is acted on.
    var routeIdentifier: String { containerName.isEmpty ? containerID : containerName }

    init(entry: NodexShortcutContainerCatalogEntry) {
        self.id = entry.savedIdentifier
        self.serverID = entry.serverID
        self.serverDisplayName = entry.serverDisplayName
        self.serverGroupName = entry.serverGroupName
        self.containerID = entry.containerID
        self.containerName = entry.containerName
        self.image = entry.image
        self.composeProject = entry.composeProject
        self.podName = entry.podName
    }
}

struct NodexContainerQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [NodexContainerEntity] {
        let containers = NodexShortcutContainerCatalogStore.loadContainers()
        return identifiers.compactMap { identifier -> NodexContainerEntity? in
            // Older Shortcuts saved the container ID (`entry.id`); they resolve while the catalogue knows it.
            guard let entry = containers.first(where: { $0.savedIdentifier == identifier || $0.id == identifier })
            else { return nil }
            var entity = NodexContainerEntity(entry: entry)
            entity.id = identifier
            return entity
        }
    }

    func entities(matching string: String) async throws -> [NodexContainerEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return try await suggestedEntities() }
        return NodexShortcutContainerCatalogStore.loadContainers()
            .filter { container in
                container.containerName.lowercased().contains(query)
                    || container.image.lowercased().contains(query)
                    || container.serverDisplayName.lowercased().contains(query)
                    || (container.serverGroupName?.lowercased().contains(query) == true)
                    || (container.composeProject?.lowercased().contains(query) == true)
                    || (container.podName?.lowercased().contains(query) == true)
            }
            .sorted(by: containerCatalogSort)
            .map(NodexContainerEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [NodexContainerEntity] {
        guard NodexShortcutListing.isAllowed else { return [] }
        return NodexShortcutContainerCatalogStore.loadContainers()
            .sorted(by: containerCatalogSort)
            .map(NodexContainerEntity.init(entry:))
    }

    private func containerCatalogSort(
        _ lhs: NodexShortcutContainerCatalogEntry,
        _ rhs: NodexShortcutContainerCatalogEntry
    ) -> Bool {
        NodexShortcutCatalogOrder.precedes(
            (lhs.serverDisplayName, lhs.containerName, lhs.id), (rhs.serverDisplayName, rhs.containerName, rhs.id))
    }
}

struct OpenNodexTabIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Nodex Tab"
    static let description = IntentDescription("Open Nodex on a chosen tab.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Tab")
    var tab: NodexTabIntentValue

    init() {
        self.tab = .overview
    }

    init(tab: NodexTabIntentValue) {
        self.tab = tab
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: tab.rawValue,
                serverID: nil,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: false,
                shouldRefresh: false,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct OpenServerInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Server in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen server and tab.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    @Parameter(title: "Tab")
    var tab: NodexTabIntentValue

    init() {
        self.tab = .overview
    }

    init(server: NodexServerEntity, tab: NodexTabIntentValue = .overview) {
        self.server = server
        self.tab = tab
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: tab.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: false,
                shouldRefresh: false,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RefreshCurrentServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Current Server"
    static let description = IntentDescription("Open Nodex and refresh the current server.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.overview.rawValue,
                serverID: nil,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true
                ,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RefreshServerInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Server in Nodex"
    static let description = IntentDescription("Open Nodex and refresh a chosen server.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    init() {}

    init(server: NodexServerEntity) {
        self.server = server
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.overview.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true
                ,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct OpenServiceInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Service in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen service and load its detail view.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Service")
    var service: NodexServiceEntity

    init() {}

    init(service: NodexServiceEntity) {
        self.service = service
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.services.rawValue,
                serverID: service.serverID,
                serviceID: service.unitName,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct OpenContainerInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Container in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen container and load its detail view.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Container")
    var container: NodexContainerEntity

    init() {}

    init(container: NodexContainerEntity) {
        self.container = container
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.docker.rawValue,
                serverID: container.serverID,
                serviceID: nil,
                containerID: container.routeIdentifier,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RunServiceActionInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Service Action in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen service and arm a confirmed action.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Service")
    var service: NodexServiceEntity

    @Parameter(title: "Action")
    var action: NodexServiceShortcutActionValue

    init() {
        self.action = .restart
    }

    init(service: NodexServiceEntity, action: NodexServiceShortcutActionValue = .restart) {
        self.service = service
        self.action = action
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.services.rawValue,
                serverID: service.serverID,
                serviceID: service.unitName,
                containerID: nil,
                serviceActionIdentifier: action.rawValue,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RunContainerActionInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Container Action in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen container and arm a confirmed action.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Container")
    var container: NodexContainerEntity

    @Parameter(title: "Action")
    var action: NodexContainerShortcutActionValue

    init() {
        self.action = .restart
    }

    init(container: NodexContainerEntity, action: NodexContainerShortcutActionValue = .restart) {
        self.container = container
        self.action = action
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.docker.rawValue,
                serverID: container.serverID,
                serviceID: nil,
                containerID: container.routeIdentifier,
                serviceActionIdentifier: nil,
                containerActionIdentifier: action.rawValue,
                shouldConnect: true,
                shouldRefresh: true,
                settingsToolIdentifier: nil,
                settingsToolAutoRun: false,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RunHealthChecksInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Health Checks in Nodex"
    static let description = IntentDescription("Open Nodex, switch to a chosen server, and run health rules.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    init() {}

    init(server: NodexServerEntity) {
        self.server = server
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.settings.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: true,
                settingsToolIdentifier: "healthRules",
                settingsToolAutoRun: true,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct OpenLogsInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Logs in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen server and load recent logs.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    init() {}

    init(server: NodexServerEntity) {
        self.server = server
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.settings.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: false,
                settingsToolIdentifier: "logs",
                settingsToolAutoRun: true,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct RunUptimeChecksInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Uptime Checks in Nodex"
    static let description = IntentDescription("Open Nodex on a chosen server and run uptime checks.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    init() {}

    init(server: NodexServerEntity) {
        self.server = server
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.settings.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: false,
                settingsToolIdentifier: "uptime",
                settingsToolAutoRun: true,
                includeDockerInSupportBundle: true
            )
        )
        return .result()
    }
}

struct CreateSupportBundleInNodexIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Support Bundle in Nodex"
    static let description = IntentDescription("Open Nodex, switch to a chosen server, and build a support bundle.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Server")
    var server: NodexServerEntity

    @Parameter(title: "Include Docker")
    var includeDocker: Bool

    init() {
        self.includeDocker = true
    }

    init(server: NodexServerEntity, includeDocker: Bool = true) {
        self.server = server
        self.includeDocker = includeDocker
    }

    func perform() async throws -> some IntentResult {
        NodexIntentRouteStore.queue(
            NodexIntentRoute(
                tabIdentifier: NodexTabIntentValue.settings.rawValue,
                serverID: server.id,
                serviceID: nil,
                containerID: nil,
                serviceActionIdentifier: nil,
                containerActionIdentifier: nil,
                shouldConnect: true,
                shouldRefresh: false,
                settingsToolIdentifier: "supportBundle",
                settingsToolAutoRun: true,
                includeDockerInSupportBundle: includeDocker
            )
        )
        return .result()
    }
}

struct NodexAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .teal }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshCurrentServerIntent(),
            phrases: [
                "Refresh server in \(.applicationName)",
                "Update server status in \(.applicationName)",
            ],
            shortTitle: "Refresh Server",
            systemImageName: "arrow.clockwise"
        )
        AppShortcut(
            intent: RefreshServerInNodexIntent(),
            phrases: [
                "Refresh \(\.$server) in \(.applicationName)",
                "Update \(\.$server) in \(.applicationName)",
            ],
            shortTitle: "Refresh Chosen Server",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: OpenServiceInNodexIntent(),
            phrases: [
                "Open \(\.$service) in \(.applicationName)",
                "Show service \(\.$service) in \(.applicationName)",
            ],
            shortTitle: "Open Service",
            systemImageName: "gearshape.2"
        )
        AppShortcut(
            intent: OpenContainerInNodexIntent(),
            phrases: [
                "Open \(\.$container) in \(.applicationName)",
                "Show container \(\.$container) in \(.applicationName)",
            ],
            shortTitle: "Open Container",
            systemImageName: "shippingbox"
        )
        AppShortcut(
            intent: RunServiceActionInNodexIntent(),
            phrases: [
                "Run service action in \(.applicationName)",
                "Manage \(\.$service) in \(.applicationName)",
            ],
            shortTitle: "Service Action",
            systemImageName: "gearshape.2"
        )
        AppShortcut(
            intent: RunContainerActionInNodexIntent(),
            phrases: [
                "Run container action in \(.applicationName)",
                "Manage \(\.$container) in \(.applicationName)",
            ],
            shortTitle: "Container Action",
            systemImageName: "shippingbox"
        )
        AppShortcut(
            intent: RunHealthChecksInNodexIntent(),
            phrases: [
                "Run health checks for \(\.$server) in \(.applicationName)",
                "Check server health for \(\.$server) in \(.applicationName)",
            ],
            shortTitle: "Run Health Checks",
            systemImageName: "heart.text.square"
        )
        AppShortcut(
            intent: OpenLogsInNodexIntent(),
            phrases: [
                "Open logs for \(\.$server) in \(.applicationName)",
                "Show recent logs for \(\.$server) in \(.applicationName)",
            ],
            shortTitle: "Open Logs",
            systemImageName: "doc.text.magnifyingglass"
        )
        AppShortcut(
            intent: RunUptimeChecksInNodexIntent(),
            phrases: [
                "Run uptime checks for \(\.$server) in \(.applicationName)",
                "Check uptime for \(\.$server) in \(.applicationName)",
            ],
            shortTitle: "Run Uptime Checks",
            systemImageName: "network"
        )
        AppShortcut(
            intent: CreateSupportBundleInNodexIntent(),
            phrases: [
                "Create support bundle for \(\.$server) in \(.applicationName)",
                "Collect support bundle for \(\.$server) in \(.applicationName)",
            ],
            shortTitle: "Create Bundle",
            systemImageName: "shippingbox"
        )
    }
}

extension NodexAppShortcuts {
    /// Tells the system that the names in the phrases changed. It learns them only from this call, so without it a
    /// server added after the installation is unknown to "Refresh <server> in Nodex".
    static func phraseNamesDidChange() {
        updateAppShortcutParameters()
    }
}
