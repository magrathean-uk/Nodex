import Foundation
import NodexCore

/// Read side of the widget health cache. Shared by the app and the widget extension, so
/// it stays Foundation plus NodexCore only: no UIKit, StoreKit, SwiftData or app types.
/// The app alone writes the file (`HealthWidgetCacheWriter`).
struct HealthWidgetCache: Sendable {
    static let appGroupIdentifier = "group.com.magrathean.nodexApp.health"
    static let fileName = "health-widget.json"

    /// `nil` when the App Group container is unavailable (entitlement missing, or a test
    /// process): every read is then "unavailable".
    let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    init() {
        self.init(
            fileURL: FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)?
                .appendingPathComponent(Self.fileName, isDirectory: false))
    }

    /// The current snapshot, or `nil` when the container or file is missing, unreadable,
    /// corrupt or of an unsupported version. Never a partial snapshot.
    func load() -> HealthWidgetSnapshot? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return HealthWidgetSnapshot.decode(data)
    }
}
