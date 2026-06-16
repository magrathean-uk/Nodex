import Foundation

/// Splits marker-delimited SSH command output into named sections.
///
/// A section header is a line of the form `[NAME]` where `NAME` is an
/// uppercase token (A–Z, 0–9, `_`). The uppercase constraint is load-bearing:
/// `systemctl --output=json` (and similar) emit a single-line JSON array such
/// as `[{"unit":"nginx.service",...}]`, which also starts with `[` and ends
/// with `]`. Treating that line as a section header would consume it and leave
/// the real section body empty — the cause of an empty Services list on modern
/// systemd hosts (systemd ≥246, where the JSON path is preferred). Requiring an
/// uppercase token cleanly distinguishes headers from JSON payloads, which
/// contain `{`, `"`, `:`, and lowercase characters.
public enum SectionedOutputParser {
    public static func split(_ raw: String) -> [String: String] {
        var map: [String: String] = [:]
        var currentKey: String?
        var buffer: [String] = []

        func flush() {
            guard let key = currentKey else { return }
            map[key] = buffer.joined(separator: "\n")
        }

        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            if isSectionHeader(line) {
                flush()
                currentKey = String(line.dropFirst().dropLast())
                buffer = []
            } else {
                buffer.append(String(line))
            }
        }
        flush()
        return map
    }

    /// True only for `[NAME]` where NAME is a non-empty uppercase token. JSON
    /// arrays/objects (`[{...}]`, `[]`) and lowercase content are not headers.
    public static func isSectionHeader(_ line: Substring) -> Bool {
        guard line.hasPrefix("["), line.hasSuffix("]") else { return false }
        let inner = line.dropFirst().dropLast()
        guard !inner.isEmpty else { return false }
        return inner.allSatisfy { character in
            character == "_" || character.isNumber || (character.isLetter && character.isUppercase)
        }
    }
}
