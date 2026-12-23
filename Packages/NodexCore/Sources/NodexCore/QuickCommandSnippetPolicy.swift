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
        return TmuxWorkspacePolicyLogic.problem(withText: value.command)
    }

    public static func defaultSnippets() -> [QuickCommandSnippet] {
        [
            QuickCommandSnippet(title: "Uptime", command: "uptime", mode: .insertOnly),
            QuickCommandSnippet(title: "Disk", command: "df -hPT", mode: .insertOnly),
            QuickCommandSnippet(title: "Failed services", command: "systemctl --failed --type=service", mode: .insertOnly)
        ]
    }

    /// `snippets` with the built-in ones that are missing added at the end. What the user saved stays as it is.
    public static func addingMissingDefaults(to snippets: [QuickCommandSnippet]) -> [QuickCommandSnippet] {
        let commands = Set(snippets.map(\.command))
        return snippets + defaultSnippets().filter { !commands.contains($0.command) }
    }
}
