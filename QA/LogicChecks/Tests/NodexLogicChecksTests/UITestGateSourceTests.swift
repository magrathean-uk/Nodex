import Foundation
import Testing

/// Release (App Store) builds must ignore the UI-test launch arguments: every
/// reference to a NODEX_UI_TEST argument or key, and the Keychain wipe in the
/// UI-test reset path, has to sit inside an active `#if DEBUG` region. A LogicChecks
/// target cannot compile the app in Release, so this scans the source.
struct UITestGateSourceTests {
    /// Blanks comments (line and nested block), keeping string literals, so a
    /// commented-out call cannot satisfy or trip a check. Newlines are kept.
    static func stripComments(_ source: String) -> String {
        let c = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        let n = c.count
        while i < n {
            if c[i] == "/", i + 1 < n, c[i + 1] == "/" {
                while i < n, c[i] != "\n" { out.append(" "); i += 1 }
            } else if c[i] == "/", i + 1 < n, c[i + 1] == "*" {
                var depth = 0
                while i < n {
                    if c[i] == "/", i + 1 < n, c[i + 1] == "*" {
                        depth += 1; out.append(" "); out.append(" "); i += 2
                    } else if c[i] == "*", i + 1 < n, c[i + 1] == "/" {
                        depth -= 1; out.append(" "); out.append(" "); i += 2
                        if depth == 0 { break }
                    } else {
                        out.append(c[i] == "\n" ? "\n" : " "); i += 1
                    }
                }
            } else if c[i] == "\"" {
                // Plain string literal: copy through the closing quote so "//" inside it survives.
                out.append(c[i]); i += 1
                while i < n, c[i] != "\"", c[i] != "\n" {
                    if c[i] == "\\", i + 1 < n { out.append(c[i]); i += 1 }
                    out.append(c[i]); i += 1
                }
                if i < n, c[i] == "\"" { out.append(c[i]); i += 1 }
            } else {
                out.append(c[i]); i += 1
            }
        }
        return String(out)
    }

    /// Lines of `source` (comments stripped) that are not inside an active `#if DEBUG`
    /// branch, as (1-based line number, text). `#else` and `#elseif` leave the branch;
    /// any other condition (including `!DEBUG` and compound ones) never counts as DEBUG.
    static func linesOutsideDebug(_ source: String) -> [(Int, String)] {
        var stack: [Bool] = []  // true while this nesting level is an active DEBUG branch
        var result: [(Int, String)] = []
        for (index, line) in stripComments(source).components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                stack.append(trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces) == "DEBUG")
            } else if trimmed.hasPrefix("#elseif") || trimmed == "#else" {
                if !stack.isEmpty { stack[stack.count - 1] = false }
            } else if trimmed == "#endif" {
                if !stack.isEmpty { stack.removeLast() }
            } else if !trimmed.isEmpty, !stack.contains(true) {
                result.append((index + 1, trimmed))
            }
        }
        return result
    }

    private static func appSources() throws -> [(String, String)] {
        let root = SourceHarness.repoFile("Nodex/").path
        return try SourceScan.swiftFiles(roots: ["Nodex/"]).map { url in
            (
                String(url.path.dropFirst(root.count)),
                try String(contentsOf: url, encoding: .utf8)
            )
        }
    }

    @Test
    func uiTestArgumentsAreOnlyReadInDebugBuilds() throws {
        var offenders: [String] = []
        for (path, text) in try Self.appSources() {
            for (line, code) in Self.linesOutsideDebug(text) where code.contains("NODEX_UI_TEST") {
                offenders.append("\(path):\(line): \(code)")
            }
        }
        #expect(offenders.isEmpty, "UI-test arguments read outside #if DEBUG: \(offenders)")
    }

    @Test
    func uiTestResetKeychainWipeIsDebugOnly() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/App/UITestBootstrap.swift"),
            encoding: .utf8
        )
        let outside = Self.linesOutsideDebug(text).map(\.1)
        #expect(text.contains("KeychainHelper.deleteAll()"), "the reset path moved: update this check")
        #expect(
            !outside.contains { $0.contains("KeychainHelper.deleteAll(") || $0.contains("removePersistentDomain") },
            "UI-test reset wipes state outside #if DEBUG: \(outside)"
        )
    }

    @Test
    func releaseStubsKeepTheBootstrapAPIInert() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/App/UITestBootstrap.swift"),
            encoding: .utf8
        )
        let outside = Self.linesOutsideDebug(text).map(\.1).joined(separator: "\n")
        // The non-DEBUG branch still declares every call site's symbol, all inert.
        #expect(outside.contains("static var isEnabled: Bool { false }"))
        #expect(outside.contains("static var keyFixture: IdentityFixture? { nil }"))
        #expect(outside.contains("static func prepareProcess()"))
        #expect(outside.contains("static func resetPersistentStateIfNeeded(using container: ModelContainer)"))
    }

    @Test
    func gateScannerIgnoresCommentsAndFollowsConditionals() {
        let source = """
        // "-NODEX_UI_TESTING" in a comment
        #if DEBUG
        let a = "-NODEX_UI_TESTING"
        #else
        let b = "-NODEX_UI_TESTING" // real use in the release branch
        #endif
        #if !DEBUG
        let c = "x"
        #endif
        /* let d = 1 */
        """
        let outside = Self.linesOutsideDebug(source).map(\.1)
        #expect(outside == ["let b = \"-NODEX_UI_TESTING\"", "let c = \"x\""])
    }
}
