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
/// author to update both the source and `docs/improvement/keychain-audit.md`.
struct KeychainAccessibilityChecksTests {
    /// Production source roots scanned by the audit. Tests directories,
    /// vendored SwiftPM checkouts, and DerivedData live elsewhere.
    private static let productionRoots = [
        "Nodex/",
        "Packages/NodexCore/Sources/",
    ]

    private func enumerateProductionSwiftFiles() throws -> [URL] {
        let fm = FileManager.default
        var collected: [URL] = []
        for root in Self.productionRoots {
            let rootURL = SourceHarness.repoFile(root)
            guard
                let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }
            for case let url as URL in enumerator
            where url.pathExtension == "swift" {
                collected.append(url)
            }
        }
        return collected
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

    @Test
    func secItemCallsAreConfinedToKeychainHelper() throws {
        let secItemSymbols = [
            "SecItemAdd",
            "SecItemUpdate",
            "SecItemCopyMatching",
            "SecItemDelete",
        ]
        let allowedFile = "Nodex/Models/Models.swift"

        for url in try enumerateProductionSwiftFiles() {
            let relative = relativePath(of: url)
            // Tests directories shouldn't be scanned, but be defensive.
            guard !relative.contains("/Tests/") else { continue }

            let text = try String(contentsOf: url, encoding: .utf8)
            for symbol in secItemSymbols where text.contains(symbol) {
                #expect(
                    relative == allowedFile,
                    "\(symbol) usage outside KeychainHelper at \(relative)"
                )
            }
        }
    }

    @Test
    func everySecItemAddOrUpdateUsesWhenUnlockedThisDeviceOnly() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"),
            encoding: .utf8
        )

        // The helper currently has 1 SecItemAdd and 1 SecItemUpdate. Each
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
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"),
            encoding: .utf8
        )

        // Every SecItem* query must also disable iCloud sync. We assert
        // the synchronizable=false flag appears at least as many times as
        // the strict tier (which is paired with every add+update), since
        // reads/deletes also include the flag for query-narrowing.
        let synchronizableFalseCount = countOccurrences(
            of: "kSecAttrSynchronizable as String: kCFBooleanFalse",
            in: text
        )
        #expect(synchronizableFalseCount >= 4, "expected synchronizable=false on every SecItem* query (add, update, read, delete, deleteAll)")
    }

    @Test
    func noWeakerAccessibilityTierAppearsInProduction() throws {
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

        for url in try enumerateProductionSwiftFiles() {
            let relative = relativePath(of: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            for weakTier in weakerTiers where text.contains(weakTier) {
                #expect(
                    Bool(false),
                    "weaker Keychain tier '\(weakTier)' present at \(relative)"
                )
            }

            let whenUnlockedAny = countOccurrences(of: "WhenUnlocked", in: text)
            let whenUnlockedStrict = countOccurrences(
                of: "WhenUnlockedThisDeviceOnly",
                in: text
            )
            #expect(
                whenUnlockedAny == whenUnlockedStrict,
                "found bare 'WhenUnlocked' (allows backup migration) at \(relative)"
            )
        }
    }

    @Test
    func keychainServiceScopeUsesBundleIdentifier() throws {
        // Service scope must be the app's bundle id so Keychain items
        // don't leak across apps. Hardcoding a string is brittle; verify
        // the helper derives it from `Bundle.main.bundleIdentifier`.
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"),
            encoding: .utf8
        )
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
