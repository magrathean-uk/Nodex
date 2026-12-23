import Foundation

/// A licence or notices file cut into pieces that a list can show one at a time. The words and the line breaks stay
/// as they are; only the marks of headings, code fences, rules and tables go.
public enum NoticesDocument {
    public enum Block: Equatable, Sendable {
        case heading(String)
        case text(String)
    }

    public static func blocks(from document: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []

        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.text(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        for line in document.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "---" || line.hasPrefix("```") {
                endParagraph()
            } else if let heading = Self.heading(in: line) {
                endParagraph()
                blocks.append(.heading(heading))
            } else if trimmed.hasPrefix("|"), trimmed.hasSuffix("|") {
                endParagraph()
                // One cell to a line, because a phone is too narrow for the columns.
                let cells = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.contains(where: { !$0.allSatisfy { "-: ".contains($0) } }) {
                    blocks.append(.text(cells.filter { !$0.isEmpty }.joined(separator: "\n")))
                }
            } else {
                paragraph.append(String(line))
            }
        }
        endParagraph()
        return blocks
    }

    private static func heading(in line: Substring) -> String? {
        let marks = line.prefix { $0 == "#" }
        guard (1...6).contains(marks.count) else { return nil }
        let rest = line.dropFirst(marks.count)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
