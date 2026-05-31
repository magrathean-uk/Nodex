import Foundation

public enum ServerMetadataPolicy {
    public static func normalizeGroup(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func parseTags(_ raw: String) -> [String] {
        let pieces = raw
            .replacingOccurrences(of: "\n", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        var seen: Set<String> = []
        var tags: [String] = []
        for piece in pieces {
            let folded = piece.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard !seen.contains(folded) else { continue }
            seen.insert(folded)
            tags.append(piece)
        }

        return tags.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    public static func joinedTags(_ tags: [String]) -> String {
        tags.joined(separator: ", ")
    }
}
