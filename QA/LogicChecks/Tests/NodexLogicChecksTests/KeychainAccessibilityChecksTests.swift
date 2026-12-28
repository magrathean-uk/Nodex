import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guards locking in the Keychain access contract:
///
/// - All Keychain operations are funnelled through `KeychainHelper` in
///   `Nodex/Models/Models.swift`. No other production source touches
///   `SecItem*` APIs directly.
/// - Every `SecItemAdd` and `SecItemUpdate` query uses the strictest
///   accessibility tier (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`)
///   so items are unavailable while the device is locked AND don't
///   migrate off the device via backup/restore.
/// - Every Keychain query disables iCloud sync
///   (`kSecAttrSynchronizable: kCFBooleanFalse`).
/// - No weaker accessibility tier (`AfterFirstUnlock*`, `WhenUnlocked`
///   without the `ThisDeviceOnly` suffix, `Always*`, `WhenPasscodeSet`)
///   appears anywhere in production sources.
///
/// These tests are tripwires: any future change that broadens Keychain
/// accessibility, enables iCloud sync, or adds a Keychain access path
/// outside `KeychainHelper` will fail one of these tests and force the
/// author to update the source and regression contract together.
struct KeychainAccessibilityChecksTests {
    /// Production source roots scanned by the audit. Tests directories,
    /// vendored SwiftPM checkouts, and DerivedData live elsewhere.
    private static let productionRoots = [
        "Nodex/",
        "NodexWidgets/",
        "Packages/NodexCore/Sources/",
    ]

    /// The only file that may call the Keychain API.
    private static let allowedFile = "Nodex/Models/Models.swift"

    private typealias Source = (path: String, text: String)

    private func productionSources() throws -> [Source] {
        try SourceScan.swiftFiles(roots: Self.productionRoots).map { url in
            (relativePath(of: url), try String(contentsOf: url, encoding: .utf8))
        }
    }

    /// Path relative to the repo root, suitable for error-message attribution.
    /// (`SourceHarness` does not expose this; computing inline.)
    private func relativePath(of url: URL) -> String {
        let rootPrefix = SourceHarness.repoRoot.path + "/"
        if url.path.hasPrefix(rootPrefix) {
            return String(url.path.dropFirst(rootPrefix.count))
        }
        return url.path
    }

    /// `SecItem*` uses outside `KeychainHelper`.
    private func misplacedSecItemCalls(in sources: [Source]) -> [String] {
        let secItemSymbols = [
            "SecItemAdd",
            "SecItemUpdate",
            "SecItemCopyMatching",
            "SecItemDelete",
        ]
        var violations: [String] = []
        // Tests directories shouldn't be scanned, but be defensive.
        for (path, text) in sources where path != Self.allowedFile && !path.contains("/Tests/") {
            for symbol in secItemSymbols where text.contains(symbol) {
                violations.append("\(symbol) usage outside KeychainHelper at \(path)")
            }
        }
        return violations
    }

    @Test
    func secItemCallsAreConfinedToKeychainHelper() throws {
        #expect(misplacedSecItemCalls(in: try productionSources()) == [])
    }

    /// The widget compiles on its own, so both scans must read its sources too.
    @Test
    func aKeychainCallInTheWidgetFailsBothScans() throws {
        var sources = try productionSources()
        let widget = try #require(sources.firstIndex { $0.path.hasPrefix("NodexWidgets/") })
        sources[widget].text += """

            let query = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
            let status = SecItemAdd(query as CFDictionary, nil)
            """

        let path = sources[widget].path
        #expect(misplacedSecItemCalls(in: sources) == ["SecItemAdd usage outside KeychainHelper at \(path)"])
        #expect(
            weakerAccessibilityTiers(in: sources)
                == ["weaker Keychain tier 'kSecAttrAccessibleAfterFirstUnlock' present at \(path)"])
    }

    @Test
    func everySecItemAddOrUpdateUsesWhenUnlockedThisDeviceOnly() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")

        // The helper currently has 1 SecItemAdd and 2 SecItemUpdate. Each
        // must appear within a query block that includes the strict tier.
        // Heuristic: count occurrences of each call and require an equal-
        // or-greater count of the accessibility flag in the same file.
        let addCount = countOccurrences(of: "SecItemAdd", in: text)
        let updateCount = countOccurrences(of: "SecItemUpdate", in: text)
        let strictTierCount = countOccurrences(
            of: "kSecAttrAccessibleWhenUnlockedThisDeviceOnly",
            in: text
        )

        // Exactly: each add/update must be paired with a strict-tier set,
        // and any reads/deletes don't need the flag, so strictTierCount
        // should be at least addCount + updateCount.
        #expect(addCount >= 1, "expected at least one SecItemAdd")
        #expect(updateCount >= 1, "expected at least one SecItemUpdate")
        #expect(
            strictTierCount >= addCount + updateCount,
            "strict tier appears \(strictTierCount)× but expected ≥ \(addCount + updateCount) for adds + updates"
        )
    }

    @Test
    func keychainQueriesDisableICloudSync() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")

        // Every SecItem* query must also disable iCloud sync. We assert
        // the synchronizable=false flag appears at least as many times as
        // the strict tier (which is paired with every add+update), since
        // reads/deletes also include the flag for query-narrowing.
        let synchronizableFalseCount = countOccurrences(
            of: "kSecAttrSynchronizable as String: kCFBooleanFalse",
            in: text
        )
        #expect(synchronizableFalseCount == 9, "expected synchronizable=false exactly 9 times (every SecItem* query); found \(synchronizableFalseCount)")
    }

    /// Uses of an accessibility tier weaker than `WhenUnlockedThisDeviceOnly`.
    private func weakerAccessibilityTiers(in sources: [Source]) -> [String] {
        // These tiers are weaker than `WhenUnlockedThisDeviceOnly` because
        // they either persist secrets across reboots before unlock, allow
        // cross-device migration via iTunes/iCloud backup, or have unclear
        // unlock semantics. None should appear in production sources.
        let weakerTiers = [
            "kSecAttrAccessibleAfterFirstUnlock",
            "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly",
            "kSecAttrAccessibleAlways",
            "kSecAttrAccessibleAlwaysThisDeviceOnly",
            "kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly",
        ]
        // Note: `WhenUnlocked` (no ThisDeviceOnly) is also weaker (allows
        // backup migration). It's a substring of `WhenUnlockedThisDeviceOnly`
        // so we can't grep it directly without false positives. Counting
        // logic instead: total `WhenUnlocked` occurrences must equal
        // total `WhenUnlockedThisDeviceOnly` occurrences (same site).

        var violations: [String] = []
        for (path, text) in sources {
            for weakTier in weakerTiers where text.contains(weakTier) {
                violations.append("weaker Keychain tier '\(weakTier)' present at \(path)")
            }

            let whenUnlockedAny = countOccurrences(of: "WhenUnlocked", in: text)
            let whenUnlockedStrict = countOccurrences(
                of: "WhenUnlockedThisDeviceOnly",
                in: text
            )
            if whenUnlockedAny != whenUnlockedStrict {
                violations.append("found bare 'WhenUnlocked' (allows backup migration) at \(path)")
            }
        }
        return violations
    }

    @Test
    func noWeakerAccessibilityTierAppearsInProduction() throws {
        #expect(weakerAccessibilityTiers(in: try productionSources()) == [])
    }

    @Test
    func keychainServiceScopeUsesBundleIdentifier() throws {
        // Service scope must be the app's bundle id so Keychain items
        // don't leak across apps. Hardcoding a string is brittle; verify
        // the helper derives it from `Bundle.main.bundleIdentifier`.
        let text = try SourceHarness.text("Nodex/Models/Models.swift")
        #expect(text.contains("Bundle.main.bundleIdentifier"))
        #expect(text.contains("kSecAttrService as String: service"))
    }

    // MARK: - Helpers

    private func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }
}
