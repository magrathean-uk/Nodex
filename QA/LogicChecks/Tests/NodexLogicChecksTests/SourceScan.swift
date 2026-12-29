import Foundation
import Testing

/// Shared source-scan helpers for the repository guards.
enum SourceScan {
    /// Production source roots scanned by the audits.
    static let productionRoots = [
        "Nodex/",
        "Packages/NodexCore/Sources/",
    ]

    /// Every production Swift file under `roots`. Throws when a root is missing or
    /// holds no Swift files, so a moved directory cannot turn a guard vacuous.
    static func swiftFiles(roots: [String] = productionRoots) throws -> [URL] {
        var collected: [URL] = []
        for root in roots {
            let rootURL = SourceHarness.repoFile(root)
            guard
                let enumerator = FileManager.default.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                throw SourceScanError.emptyRoot(root)
            }
            var found = 0
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                collected.append(url)
                found += 1
            }
            if found == 0 { throw SourceScanError.emptyRoot(root) }
        }
        return collected
    }

    /// Returns `source` with comments and string literal contents blanked to spaces
    /// (newlines kept), so token checks cannot match prose or a commented-out call.
    /// Handles line and nested block comments, plain, multi-line and raw (`#"..."#`)
    /// strings, and skips balanced `\(...)` interpolations.
    static func stripCommentsAndStrings(_ source: String) -> String {
        strip(source, keepsStrings: false).code
    }

    /// The same for comments alone: string literals stay as written, for a check on what they say. Throws when a
    /// comment or a string is still open at the end, because everything after its start went unread.
    static func stripComments(_ source: String) throws -> String {
        let result = strip(source, keepsStrings: true)
        guard result.isClosed else { throw SourceScanError.unterminated }
        return result.code
    }

    private static func strip(_ source: String, keepsStrings: Bool) -> (code: String, isClosed: Bool) {
        let c = Array(source.unicodeScalars)
        var isClosed = true
        var out = String.UnicodeScalarView()
        var i = 0
        let n = c.count
        func blank(_ ch: Unicode.Scalar) { out.append(ch == "\n" ? "\n" : " ") }
        func lineCommentEnd(from start: Int) -> Int {
            var end = start + 2
            while end < n, c[end] != "\n" { end += 1 }
            return end
        }

        func blockCommentEnd(from start: Int) -> Int? {
            var end = start + 2
            var depth = 1
            while end + 1 < n {
                switch (c[end], c[end + 1]) {
                case ("/", "*"):
                    depth += 1
                    end += 2
                case ("*", "/"):
                    depth -= 1
                    end += 2
                    if depth == 0 { return end }
                default:
                    end += 1
                }
            }
            return nil
        }

        func stringStart(at start: Int) -> (quote: Int, width: Int, hashes: Int)? {
            var quote = start
            while quote < n, c[quote] == "#" { quote += 1 }
            guard quote < n, c[quote] == "\"" else { return nil }
            let triple = quote + 2 < n && c[quote + 1] == "\"" && c[quote + 2] == "\""
            return (quote, triple ? 3 : 1, quote - start)
        }

        func stringEnd(_ opening: (quote: Int, width: Int, hashes: Int)) -> Int? {
            var index = opening.quote + opening.width
            while index < n {
                if c[index] == "\"" {
                    var end = index
                    while end < n, end - index < opening.width, c[end] == "\"" { end += 1 }
                    if end - index == opening.width {
                        let hashes = end
                        while end < n, end - hashes < opening.hashes, c[end] == "#" { end += 1 }
                        if end - hashes == opening.hashes { return end }
                    }
                } else if c[index] == "\\" {
                    var escaped = index + 1
                    while escaped < n, escaped - index - 1 < opening.hashes, c[escaped] == "#" { escaped += 1 }
                    if escaped < n, escaped - index - 1 == opening.hashes {
                        if c[escaped] == "(" {
                            guard let end = interpolationEnd(from: escaped) else { return nil }
                            index = end
                        } else {
                            index = escaped + 1
                        }
                        continue
                    }
                }
                index += 1
            }
            return nil
        }

        func interpolationEnd(from start: Int) -> Int? {
            var index = start + 1
            var depth = 1
            while index < n {
                if let opening = stringStart(at: index) {
                    guard let end = stringEnd(opening) else { return nil }
                    index = end
                    continue
                }
                if c[index] == "/", index + 1 < n {
                    if c[index + 1] == "/" {
                        index = lineCommentEnd(from: index)
                        continue
                    }
                    if c[index + 1] == "*" {
                        guard let end = blockCommentEnd(from: index) else { return nil }
                        index = end
                        continue
                    }
                }
                if c[index] == "(" { depth += 1 }
                if c[index] == ")" {
                    depth -= 1
                    if depth == 0 { return index + 1 }
                }
                index += 1
            }
            return nil
        }

        while i < n {
            if c[i] == "/", i + 1 < n, c[i + 1] == "/" {
                let end = lineCommentEnd(from: i)
                for ch in c[i..<end] { blank(ch) }
                i = end
            } else if c[i] == "/", i + 1 < n, c[i + 1] == "*" {
                let end = blockCommentEnd(from: i)
                isClosed = end != nil
                for ch in c[i..<(end ?? n)] { blank(ch) }
                i = end ?? n
            } else if let opening = stringStart(at: i) {
                let end = stringEnd(opening)
                isClosed = end != nil
                for ch in c[i..<(end ?? n)] {
                    if keepsStrings { out.append(ch) } else { blank(ch) }
                }
                i = end ?? n
            } else {
                out.append(c[i])
                i += 1
            }
        }
        return (String(out), isClosed)
    }

    /// The first `{` at or after `start` and the `}` that closes it, or nil when a `}` comes first or none closes it.
    /// `code` has its comments and strings blanked.
    static func braces<Code: Collection>(in code: Code, from start: Code.Index) -> ClosedRange<Code.Index>?
    where Code.Element == Unicode.Scalar {
        var open: Code.Index?
        var depth = 0
        var index = start
        while index < code.endIndex {
            if code[index] == "{" {
                open = open ?? index
                depth += 1
            } else if code[index] == "}" {
                depth -= 1
                guard let open else { return nil }
                if depth == 0 { return open...index }
            }
            code.formIndex(after: &index)
        }
        return nil
    }

    /// What stands between the first braces after `marker` in `code`, whose comments and strings are blanked. Empty
    /// when either is missing, so that every check still fails loudly.
    static func block(after marker: String, in code: String) -> String {
        guard let start = code.range(of: marker),
            let braces = braces(in: code.unicodeScalars, from: start.upperBound)
        else { return "" }
        return String(code[code.unicodeScalars.index(after: braces.lowerBound)..<braces.upperBound])
    }

    /// A source text with a copy of the same length in which comments and strings are blanked.
    struct Source: Sendable {
        let text: String
        private let scalars: [Unicode.Scalar]
        private let code: [Unicode.Scalar]

        init(_ text: String) {
            self.text = text
            scalars = Array(text.unicodeScalars)
            code = Array(SourceScan.stripCommentsAndStrings(text).unicodeScalars)
        }

        /// The first `limit` declarations that start with `start`, each through its closing brace, or nil for one
        /// whose braces do not close. A `start` inside a comment or a string is no declaration.
        func declarations(_ start: String, limit: Int = .max) -> [String?] {
            var found: [String?] = []
            var from = text.startIndex
            while found.count < limit, let range = text.range(of: start, range: from..<text.endIndex) {
                from = range.upperBound
                let first = text.unicodeScalars.distance(from: text.startIndex, to: range.lowerBound)
                guard code[first] == scalars[first] else { continue }
                found.append(SourceScan.braces(in: code, from: first).map { braces in
                    String(String.UnicodeScalarView(scalars[first...braces.upperBound]))
                })
            }
            return found
        }
    }

    /// Forbidden code shapes in one source text: `try!`, `as!` and `!!`
    /// outside comments and string literals.
    static func forbiddenShapes(in source: String) -> [String] {
        let code = stripCommentsAndStrings(source)
        var hits: [String] = []
        for (label, pattern) in [("try!", #"\btry!"#), ("as!", #"\bas!"#), ("!!", #"!!"#)] {
            if code.range(of: pattern, options: .regularExpression) != nil { hits.append(label) }
        }
        return hits
    }
}

enum SourceScanError: Error, CustomStringConvertible {
    case emptyRoot(String)
    case unterminated
    var description: String {
        switch self {
        case .unterminated: return "a comment or a string is still open at the end of the source; the scan did not read the rest"
        case .emptyRoot(let root): return "source scan root \(root) is missing or holds no Swift files"
        }
    }
}

/// Matcher for tracked generated-state and secret paths (repo-relative, `/` separated).
/// Mirrored by the regex in `QA/fast-checks.sh`.
enum TrackedPathGuard {
    static let forbiddenDirectories: Set<String> = ["DerivedData", ".build", "xcuserdata"]
    static let forbiddenSuffixes = [
        ".mobileprovision", ".p12", ".p8", ".pem", ".key", ".log", ".xcuserstate",
    ]
    /// The names ssh-keygen gives a key. The public half counts too: its comment names an account and a computer.
    static let forbiddenPrefixes = ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"]

    /// Reason the path must not be tracked, or nil when it is fine.
    static func violation(for path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.last else { return nil }
        if let dir = parts.dropLast().first(where: { forbiddenDirectories.contains($0) }) {
            return "\(path) is generated or local state under \(dir)/"
        }
        let lower = name.lowercased()
        if lower == ".env" || lower.hasPrefix(".env.") || forbiddenSuffixes.contains(where: { lower.hasSuffix($0) })
            || forbiddenPrefixes.contains(where: { lower.hasPrefix($0) })
        {
            return "\(path) is secret or runtime output"
        }
        return nil
    }
}
