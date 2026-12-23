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

struct NodexShortcutServiceCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var unitName: String
    var unitDescription: String
    var activeState: String
    var isFailed: Bool

    static func makeID(serverID: UUID, unitName: String) -> String {
        "\(serverID.uuidString)::\(unitName)"
    }
}

struct NodexShortcutContainerCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var serverID: UUID
    var serverDisplayName: String
    var serverGroupName: String?
    var containerID: String
    var containerName: String
    var image: String
    var status: String
    var composeProject: String?
    var podName: String?
    var isRunning: Bool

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

enum NodexIntentRouteStore {
    static func queue(_ route: NodexIntentRoute) {
        guard let data = try? JSONEncoder().encode(route) else { return }
        NodexSystemSurfaceStorage.defaults.set(data, forKey: AppViewModel.userDefaultsIntentRouteKey)
    }

    static var hasPending: Bool {
        NodexSystemSurfaceStorage.defaults.data(forKey: AppViewModel.userDefaultsIntentRouteKey) != nil
    }

    static func consume() -> NodexIntentRoute? {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: AppViewModel.userDefaultsIntentRouteKey),
            let route = try? JSONDecoder().decode(NodexIntentRoute.self, from: data)
        else {
            return nil
        }
        NodexSystemSurfaceStorage.defaults.removeObject(forKey: AppViewModel.userDefaultsIntentRouteKey)
        return route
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
    static func saveServices(_ services: [NodexShortcutServiceCatalogEntry], for serverID: UUID) {
        var catalog = loadCatalog()
        catalog[serverID] = services
        saveCatalog(catalog)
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
    static func saveContainers(_ containers: [NodexShortcutContainerCatalogEntry], for serverID: UUID) {
        var catalog = loadCatalog()
        catalog[serverID] = containers
        saveCatalog(catalog)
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
    var hostname: String
    var tags: [String]
    var hasDocker: Bool
    var isFavorite: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [groupName, hostname]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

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
        self.hostname = entry.hostname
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
        NodexShortcutServerCatalogStore.loadServers()
            .sorted(by: catalogSort)
            .map(NodexServerEntity.init(entry:))
    }

    func defaultResult() async -> NodexServerEntity? {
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
    var activeState: String
    var isFailed: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [
            serverDisplayName,
            serverGroupName?.trimmingCharacters(in: .whitespacesAndNewlines),
            activeState
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")

        return DisplayRepresentation(
            title: "\(unitName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: isFailed ? "exclamationmark.triangle.fill" : "gearshape.2.fill")
        )
    }

    init(entry: NodexShortcutServiceCatalogEntry) {
        self.id = entry.id
        self.serverID = entry.serverID
        self.serverDisplayName = entry.serverDisplayName
        self.serverGroupName = entry.serverGroupName
        self.unitName = entry.unitName
        self.unitDescription = entry.unitDescription
        self.activeState = entry.activeState
        self.isFailed = entry.isFailed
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
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return try await suggestedEntities() }
        return NodexShortcutServiceCatalogStore.loadServices()
            .filter { service in
                service.unitName.lowercased().contains(query)
                    || service.unitDescription.lowercased().contains(query)
                    || service.serverDisplayName.lowercased().contains(query)
                    || (service.serverGroupName?.lowercased().contains(query) == true)
                    || service.activeState.lowercased().contains(query)
            }
            .sorted(by: serviceCatalogSort)
            .map(NodexServiceEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [NodexServiceEntity] {
        NodexShortcutServiceCatalogStore.loadServices()
            .sorted(by: serviceCatalogSort)
            .map(NodexServiceEntity.init(entry:))
    }

    func defaultResult() async -> NodexServiceEntity? {
        let services = NodexShortcutServiceCatalogStore.loadServices()
        if let selectedServerID = NodexShortcutServerCatalogStore.selectedServerID(),
           let selected = services.first(where: { $0.serverID == selectedServerID }) {
            return NodexServiceEntity(entry: selected)
        }
        return services.sorted(by: serviceCatalogSort).first.map(NodexServiceEntity.init(entry:))
    }

    private func serviceCatalogSort(
        _ lhs: NodexShortcutServiceCatalogEntry,
        _ rhs: NodexShortcutServiceCatalogEntry
    ) -> Bool {
        if lhs.isFailed != rhs.isFailed {
            return lhs.isFailed && !rhs.isFailed
        }

        if lhs.serverDisplayName != rhs.serverDisplayName {
            return lhs.serverDisplayName.localizedCaseInsensitiveCompare(rhs.serverDisplayName) == .orderedAscending
        }

        return lhs.unitName.localizedCaseInsensitiveCompare(rhs.unitName) == .orderedAscending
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
    var status: String
    var composeProject: String?
    var podName: String?
    var isRunning: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [
            serverDisplayName,
            composeProject?.trimmingCharacters(in: .whitespacesAndNewlines),
            podName?.trimmingCharacters(in: .whitespacesAndNewlines),
            status
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")

        return DisplayRepresentation(
            title: "\(containerName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: isRunning ? "shippingbox.fill" : "shippingbox")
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
        self.status = entry.status
        self.composeProject = entry.composeProject
        self.podName = entry.podName
        self.isRunning = entry.isRunning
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
                    || container.status.lowercased().contains(query)
            }
            .sorted(by: containerCatalogSort)
            .map(NodexContainerEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [NodexContainerEntity] {
        NodexShortcutContainerCatalogStore.loadContainers()
            .sorted(by: containerCatalogSort)
            .map(NodexContainerEntity.init(entry:))
    }

    func defaultResult() async -> NodexContainerEntity? {
        let containers = NodexShortcutContainerCatalogStore.loadContainers()
        if let selectedServerID = NodexShortcutServerCatalogStore.selectedServerID(),
           let selected = containers.first(where: { $0.serverID == selectedServerID }) {
            return NodexContainerEntity(entry: selected)
        }
        return containers.sorted(by: containerCatalogSort).first.map(NodexContainerEntity.init(entry:))
    }

    private func containerCatalogSort(
        _ lhs: NodexShortcutContainerCatalogEntry,
        _ rhs: NodexShortcutContainerCatalogEntry
    ) -> Bool {
        if lhs.isRunning != rhs.isRunning {
            return lhs.isRunning && !rhs.isRunning
        }

        if lhs.serverDisplayName != rhs.serverDisplayName {
            return lhs.serverDisplayName.localizedCaseInsensitiveCompare(rhs.serverDisplayName) == .orderedAscending
        }

        return lhs.containerName.localizedCaseInsensitiveCompare(rhs.containerName) == .orderedAscending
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
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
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

    init() {
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
    }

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

    init() {
        self.service = NodexServiceEntity(
            entry: NodexShortcutServiceCatalogEntry(
                id: NodexShortcutServiceCatalogEntry.makeID(serverID: UUID(), unitName: "service"),
                serverID: UUID(),
                serverDisplayName: "Server",
                serverGroupName: nil,
                unitName: "service",
                unitDescription: "Service",
                activeState: "active",
                isFailed: false
            )
        )
    }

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

    init() {
        self.container = NodexContainerEntity(
            entry: NodexShortcutContainerCatalogEntry(
                id: NodexShortcutContainerCatalogEntry.makeID(serverID: UUID(), containerID: "container"),
                serverID: UUID(),
                serverDisplayName: "Server",
                serverGroupName: nil,
                containerID: "container",
                containerName: "container",
                image: "image:latest",
                status: "running",
                composeProject: nil,
                podName: nil,
                isRunning: true
            )
        )
    }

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
        self.service = NodexServiceEntity(
            entry: NodexShortcutServiceCatalogEntry(
                id: NodexShortcutServiceCatalogEntry.makeID(serverID: UUID(), unitName: "service"),
                serverID: UUID(),
                serverDisplayName: "Server",
                serverGroupName: nil,
                unitName: "service",
                unitDescription: "Service",
                activeState: "active",
                isFailed: false
            )
        )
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
        self.container = NodexContainerEntity(
            entry: NodexShortcutContainerCatalogEntry(
                id: NodexShortcutContainerCatalogEntry.makeID(serverID: UUID(), containerID: "container"),
                serverID: UUID(),
                serverDisplayName: "Server",
                serverGroupName: nil,
                containerID: "container",
                containerName: "container",
                image: "image:latest",
                status: "running",
                composeProject: nil,
                podName: nil,
                isRunning: true
            )
        )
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

    init() {
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
    }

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

    init() {
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
    }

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

    init() {
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
    }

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
        self.server = NodexServerEntity(
            entry: NodexShortcutServerCatalogEntry(
                id: UUID(),
                displayName: "Server",
                groupName: nil,
                hostname: "host",
                tags: [],
                hasDocker: false,
                isFavorite: false
            )
        )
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
