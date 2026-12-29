import Foundation
import Testing

/// Release (App Store) builds must ignore the UI-test launch arguments: every
/// reference to a NODEX_UI_TEST argument or key, and the Keychain wipe in the
/// UI-test reset path, has to sit inside an active `#if DEBUG` region. A LogicChecks
/// target cannot compile the app in Release, so this scans the source.
struct UITestGateSourceTests {
    /// Lines of `source` (comments stripped) that are not inside an active `#if DEBUG`
    /// branch, as (1-based line number, text). `#else` and `#elseif` leave the branch;
    /// any other condition (including `!DEBUG` and compound ones) never counts as DEBUG.
    static func linesOutsideDebug(_ source: String) throws -> [(Int, String)] {
        var stack: [Bool] = []  // true while this nesting level is an active DEBUG branch
        var result: [(Int, String)] = []
        for (index, line) in try SourceScan.stripComments(source).components(separatedBy: "\n").enumerated() {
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
            for (line, code) in try Self.linesOutsideDebug(text) where code.contains("NODEX_UI_TEST") {
                offenders.append("\(path):\(line): \(code)")
            }
        }
        #expect(offenders.isEmpty, "UI-test arguments read outside #if DEBUG: \(offenders)")
    }

    @Test
    func uiTestResetKeychainWipeIsDebugOnly() throws {
        let text = try SourceHarness.text("Nodex/App/UITestBootstrap.swift")
        let outside = try Self.linesOutsideDebug(text).map(\.1)
        #expect(text.contains("KeychainHelper.deleteAll()"), "the reset path moved: update this check")
        #expect(
            !outside.contains { $0.contains("KeychainHelper.deleteAll(") || $0.contains("removePersistentDomain") },
            "UI-test reset wipes state outside #if DEBUG: \(outside)"
        )
    }

    @Test
    func releaseStubsKeepTheBootstrapAPIInert() throws {
        let text = try SourceHarness.text("Nodex/App/UITestBootstrap.swift")
        let outside = try Self.linesOutsideDebug(text).map(\.1).joined(separator: "\n")
        // The non-DEBUG branch still declares every call site's symbol, all inert.
        #expect(outside.contains("static var isEnabled: Bool { false }"))
        #expect(outside.contains("static var usesWideCapacities: Bool { false }"))
        #expect(outside.contains("static var keyFixture: IdentityFixture? { nil }"))
        #expect(outside.contains("static func prepareProcess()"))
        #expect(outside.contains("static func resetPersistentStateIfNeeded(using container: ModelContainer)"))
    }

    @Test
    func gateScannerIgnoresCommentsAndFollowsConditionals() throws {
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
        let outside = try Self.linesOutsideDebug(source).map(\.1)
        #expect(outside == ["let b = \"-NODEX_UI_TESTING\"", "let c = \"x\""])
    }

    /// A shell glob in a multi-line string opens no comment, so what follows it is still read.
    @Test
    func gateScannerReadsOnAfterAShellGlob() throws {
        let source = """
        static let speeds = \"\"\"
        for f in /sys/class/net/*/speed; do cat "$f"; done
        \"\"\"
        let a = "-NODEX_UI_TESTING"
        """
        let outside = try Self.linesOutsideDebug(source).map(\.1)
        #expect(outside.last == "let a = \"-NODEX_UI_TESTING\"")
    }
}
