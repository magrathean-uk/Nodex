import Foundation

public enum QuickCommandSnippetMode: String, Codable, CaseIterable, Sendable {
    case insertOnly
    case sendWithConfirmation
}

public struct QuickCommandSnippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var command: String
    public var mode: QuickCommandSnippetMode

    public init(id: UUID = UUID(), title: String, command: String, mode: QuickCommandSnippetMode) {
        self.id = id
        self.title = title
        self.command = command
        self.mode = mode
    }
}

public enum QuickCommandSnippetPolicy {
    public static func normalized(_ snippet: QuickCommandSnippet) -> QuickCommandSnippet {
        QuickCommandSnippet(
            id: snippet.id,
            title: snippet.title.trimmingCharacters(in: .whitespacesAndNewlines),
            command: snippet.command.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: snippet.mode
        )
    }

    public static func validate(_ snippet: QuickCommandSnippet) -> String? {
        let value = normalized(snippet)
        guard !value.title.isEmpty else { return "Title is required." }
        guard value.title.count <= 80 else { return "Title is too long." }
        guard !value.command.isEmpty else { return "Command is required." }
        guard value.command.utf8.count <= 4_096 else { return "Command is too long." }
        guard !value.command.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return "Command contains unsupported control characters."
        }
        return nil
    }
}
