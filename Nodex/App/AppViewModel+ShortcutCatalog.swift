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
        let payload = SurfaceCatalogPayload(servers: catalog, selectedServerID: selectedServerID)
        guard surfaceCatalogGate.shouldPublish(payload) else { return }

        if let data = try? JSONEncoder().encode(ShortcutCatalogPolicy.defaultActions()) {
            NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.shortcutsCatalogKey)
        }
        NodexShortcutServerCatalogStore.save(servers: catalog, selectedServerID: selectedServerID)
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
                unitDescription: service.description,
                activeState: service.activeState,
                isFailed: service.state == .failed || service.activeState == "failed" || service.subState == "failed"
            )
        }
        NodexShortcutServiceCatalogStore.saveServices(catalog, for: serverID)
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
                status: container.status.displayName,
                composeProject: container.composeProject,
                podName: container.podName,
                isRunning: container.isRunning
            )
        }
        NodexShortcutContainerCatalogStore.saveContainers(catalog, for: serverID)
    }

    func shortcutCatalogReport() -> String {
        updateSystemSurfaceCatalog()
        let shortcuts = ShortcutCatalogPolicy.defaultActions()
            .map { "\($0.identifier) - \($0.title)" }
            .joined(separator: "\n")
        return """
        Shortcuts:
        \(shortcuts)
        """
    }
}
