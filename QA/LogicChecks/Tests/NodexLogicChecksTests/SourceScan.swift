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
        func literal(_ ch: Unicode.Scalar) { if keepsStrings { out.append(ch) } else { blank(ch) } }

        while i < n {
            let ch = c[i]
            if ch == "/", i + 1 < n, c[i + 1] == "/" {
                while i < n, c[i] != "\n" { out.append(" "); i += 1 }
                continue
            }
            if ch == "/", i + 1 < n, c[i + 1] == "*" {
                var depth = 0
                isClosed = false
                while i < n {
                    if c[i] == "/", i + 1 < n, c[i + 1] == "*" {
                        depth += 1; out.append(" "); out.append(" "); i += 2
                    } else if c[i] == "*", i + 1 < n, c[i + 1] == "/" {
                        depth -= 1; out.append(" "); out.append(" "); i += 2
                        if depth == 0 { isClosed = true; break }
                    } else {
                        blank(c[i]); i += 1
                    }
                }
                continue
            }
            // String literal start: optional run of #, then ".
            var hashes = 0
            var j = i
            while j < n, c[j] == "#" { hashes += 1; j += 1 }
            if j < n, c[j] == "\"" {
                let triple = j + 2 < n && c[j + 1] == "\"" && c[j + 2] == "\""
                let quoteLen = triple ? 3 : 1
                for idx in i..<(j + quoteLen) { literal(c[idx]) }
                i = j + quoteLen
                isClosed = false
                while i < n {
                    // Closing delimiter: quote(s) then the same number of hashes.
                    if c[i] == "\"" {
                        var k = i
                        var q = 0
                        while k < n, q < quoteLen, c[k] == "\"" { q += 1; k += 1 }
                        var h = 0
                        while k < n, h < hashes, c[k] == "#" { h += 1; k += 1 }
                        if q == quoteLen, h == hashes {
                            for idx in i..<k { literal(c[idx]) }
                            i = k
                            isClosed = true
                            break
                        }
                    }
                    if c[i] == "\\" {
                        var k = i + 1
                        var h = 0
                        while k < n, h < hashes, c[k] == "#" { h += 1; k += 1 }
                        if h == hashes, k < n {
                            if c[k] == "(" {
                                var depth = 0
                                while k < n {
                                    if c[k] == "(" { depth += 1 } else if c[k] == ")" {
                                        depth -= 1
                                        if depth == 0 { k += 1; break }
                                    }
                                    k += 1
                                }
                            } else {
                                k += 1
                            }
                            for idx in i..<k { literal(c[idx]) }
                            i = k
                            continue
                        }
                    }
                    literal(c[i]); i += 1
                }
                continue
            }
            out.append(ch)
            i += 1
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
