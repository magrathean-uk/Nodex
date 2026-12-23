import Foundation
import NodexCore

enum NodexSystemSurfaceStorage {
    nonisolated static let serversKey = "com.nodex.shortcuts.servers"
    /// Also where the app finds its own last selection at the next launch.
    nonisolated static let selectedServerIDKey = "com.nodex.shortcuts.selectedServerID"
    nonisolated static let servicesKey = "com.nodex.shortcuts.services"
    nonisolated static let containersKey = "com.nodex.shortcuts.containers"
    nonisolated static let shortcutsCatalogKey = "com.nodex.shortcuts.catalog"

    static var defaults: UserDefaults {
        .standard
    }
}
