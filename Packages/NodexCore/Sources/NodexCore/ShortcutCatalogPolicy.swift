import Foundation

public struct ShortcutCatalogAction: Codable, Equatable, Identifiable, Sendable {
    public var id: String { identifier }
    public var identifier: String
    public var title: String

    public init(identifier: String, title: String) {
        self.identifier = identifier
        self.title = title
    }
}

public enum ShortcutCatalogPolicy {
    public static func defaultActions() -> [ShortcutCatalogAction] {
        [
            .init(identifier: "nodex.refresh", title: "Refresh Server"),
            .init(identifier: "nodex.runHealthChecks", title: "Run Health Checks"),
            .init(identifier: "nodex.openLogs", title: "Open Logs"),
            .init(identifier: "nodex.createSupportBundle", title: "Create Support Bundle")
        ]
    }
}
