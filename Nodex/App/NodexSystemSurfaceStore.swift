import Foundation
import NodexCore

enum NodexSystemSurfaceStorage {
    nonisolated static let appGroupIdentifier = "group.com.magrathean.nodexApp"
    nonisolated static let serversKey = "com.nodex.shortcuts.servers"
    nonisolated static let selectedServerIDKey = "com.nodex.shortcuts.selectedServerID"
    nonisolated static let servicesKey = "com.nodex.shortcuts.services"
    nonisolated static let containersKey = "com.nodex.shortcuts.containers"
    nonisolated static let shortcutsCatalogKey = "com.nodex.shortcuts.catalog"
    nonisolated static let widgetSnapshotsKey = "com.nodex.widget.snapshots"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }
}

enum NodexWidgetSnapshotStore {
    static func save(_ snapshot: WidgetSnapshotEntry, for serverID: UUID) {
        var snapshots = loadAll()
        snapshots[serverID] = snapshot
        saveAll(snapshots)
    }

    static func removeSnapshot(for serverID: UUID) {
        var snapshots = loadAll()
        snapshots.removeValue(forKey: serverID)
        saveAll(snapshots)
    }

    static func loadSelectedSnapshot() -> WidgetSnapshotEntry? {
        if let selectedServerID = selectedServerID(),
           let selected = loadSnapshot(for: selectedServerID) {
            return selected
        }
        return loadAll()
            .values
            .sorted { $0.serverName.localizedCaseInsensitiveCompare($1.serverName) == .orderedAscending }
            .first
    }

    static func loadSnapshot(for serverID: UUID) -> WidgetSnapshotEntry? {
        loadAll()[serverID]
    }

    static func selectedServerID() -> UUID? {
        guard let rawValue = NodexSystemSurfaceStorage.defaults.string(
            forKey: NodexSystemSurfaceStorage.selectedServerIDKey
        ) else {
            return nil
        }
        return UUID(uuidString: rawValue)
    }

    private static func loadAll() -> [UUID: WidgetSnapshotEntry] {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.widgetSnapshotsKey),
            let snapshots = try? JSONDecoder().decode([UUID: WidgetSnapshotEntry].self, from: data)
        else {
            return [:]
        }
        return snapshots
    }

    private static func saveAll(_ snapshots: [UUID: WidgetSnapshotEntry]) {
        guard let data = try? JSONEncoder().encode(snapshots) else { return }
        NodexSystemSurfaceStorage.defaults.set(data, forKey: NodexSystemSurfaceStorage.widgetSnapshotsKey)
    }
}
