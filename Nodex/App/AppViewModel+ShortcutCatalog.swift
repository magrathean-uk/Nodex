import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// Everything the server shortcut catalogue stores. A write happens only when this changes.
    struct SurfaceCatalogPayload: Equatable {
        var servers: [NodexShortcutServerCatalogEntry]
        var selectedServerID: UUID?
    }

    func updateSystemSurfaceCatalog() {
        let catalog = servers.map { server in
            NodexShortcutServerCatalogEntry(
                id: server.id,
                displayName: server.displayName,
                groupName: server.groupName,
                hostname: server.hostname,
                tags: server.tags,
                hasDocker: server.capabilities?.hasDocker == true,
                isFavorite: favoriteServerIDs.contains(server.id)
            )
        }
        // A server that left takes its gates with it: its stored lists are gone, so the next listing is written again.
        let known = Set(servers.map(\.id))
        serviceCatalogGates = serviceCatalogGates.filter { known.contains($0.key) }
        containerCatalogGates = containerCatalogGates.filter { known.contains($0.key) }
        let payload = SurfaceCatalogPayload(servers: catalog, selectedServerID: selectedServerID)
        guard surfaceCatalogGate.shouldPublish(payload) else { return }

        if let data = try? JSONEncoder().encode(ShortcutCatalogPolicy.defaultActions()) {
            NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.shortcutsCatalogKey)
        }
        NodexShortcutServerCatalogStore.save(servers: catalog, selectedServerID: selectedServerID)
        NodexAppShortcuts.phraseNamesDidChange()
    }

    func updateServiceShortcutCatalog(for serverID: UUID, services: [ServiceInfo]) {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        let catalog = services.map { service in
            NodexShortcutServiceCatalogEntry(
                id: NodexShortcutServiceCatalogEntry.makeID(serverID: serverID, unitName: service.name),
                serverID: serverID,
                serverDisplayName: server.displayName,
                serverGroupName: server.groupName,
                unitName: service.name,
                unitDescription: service.description
            )
        }
        // The gate spares every poll the decoding of the lists of all servers.
        guard serviceCatalogGates[serverID, default: PublishGate()].shouldPublish(catalog) else { return }
        if NodexShortcutServiceCatalogStore.saveServices(catalog, for: serverID) {
            NodexAppShortcuts.phraseNamesDidChange()
        }
    }

    func updateContainerShortcutCatalog(for serverID: UUID, containers: [DockerContainer]) {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        let catalog = containers.map { container in
            NodexShortcutContainerCatalogEntry(
                id: NodexShortcutContainerCatalogEntry.makeID(serverID: serverID, containerID: container.id),
                serverID: serverID,
                serverDisplayName: server.displayName,
                serverGroupName: server.groupName,
                containerID: container.id,
                containerName: container.name,
                image: container.image,
                composeProject: container.composeProject,
                podName: container.podName
            )
        }
        guard containerCatalogGates[serverID, default: PublishGate()].shouldPublish(catalog) else { return }
        if NodexShortcutContainerCatalogStore.saveContainers(catalog, for: serverID) {
            NodexAppShortcuts.phraseNamesDidChange()
        }
    }
}

// MARK: - Service and container routes

extension AppViewModel {
    /// Whether the service or container a route names can be opened now. It waits for the first list of the route's
    /// server, because a list that was not read says nothing about what is on it. A route without such a target is
    /// ready at once.
    func routeTarget(for route: NodexIntentRoute) async -> IntentRouteTarget {
        guard route.serviceID != nil || route.containerID != nil else { return .ready }
        let serverID = selectedServerID
        let deadline = Date().addingTimeInterval(10)
        while true {
            let target = currentRouteTarget(for: route)
            guard target == .waiting, selectedServerID == serverID, !Task.isCancelled, Date() < deadline else {
                return target
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func currentRouteTarget(for route: NodexIntentRoute) -> IntentRouteTarget {
        let isConnected = connectionState == .connected
        if let serviceID = route.serviceID {
            return .resolve(
                isConnected: isConnected,
                isListed: services.contains { $0.id == serviceID || $0.name == serviceID },
                hasListing: hasServiceListing,
                listingFailed: servicesError != nil)
        }
        let containerID = route.containerID
        return .resolve(
            isConnected: isConnected,
            isListed: dockerContainers.contains {
                $0.id == containerID || $0.shortID == containerID || $0.name == containerID
            },
            // A server known to have no runtime has no containers to wait for.
            hasListing: dockerContainersLoaded || (dockerCapabilitiesKnown && !hasDockerRuntime),
            listingFailed: dockerError != nil || (!dockerCapabilitiesKnown && capabilityDetectionError != nil))
    }

    /// Tells the user why a Shortcut opened nothing. `name` is what the Shortcut named: a unit or a container.
    func explainUnopenedRoute(to name: String, on serverID: UUID, target: IntentRouteTarget) {
        let server = servers.first { $0.id == serverID }?.displayName ?? "the server"
        guard let message = target.userMessage(item: name, server: server) else { return }
        intentRouteNotice = .init(title: "Shortcut did not run", message: message)
    }
}
