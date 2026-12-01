import Foundation
import Testing

/// Lane F slice F4 (D104): the app publishes the app-resolved Full Access state into the
/// widget cache. The mapping is compiled out of the real SubscriptionManager.swift by
/// name; the wiring is checked on the comment-stripped source.
struct HealthWidgetAccessChecksTests {
    private static let managerPath = "Nodex/Services/Subscription/SubscriptionManager.swift"

    private static func managerSource() throws -> String {
        try String(contentsOf: SourceHarness.repoFile(managerPath), encoding: .utf8)
    }

    /// The text of the member starting at `signature` through its matching closing brace.
    private static func member(_ signature: String, in source: String) throws -> String {
        let start = try #require(source.range(of: signature)?.lowerBound, "missing \(signature)")
        let open = try #require(source[start...].firstIndex(of: "{"))
        var depth = 0
        var index = open
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 { return String(source[start...index]) }
            }
            index = source.index(after: index)
        }
        Issue.record("unbalanced braces after \(signature)")
        return ""
    }

    @Test func mappingPublishesLifetimeUntilExpiryAndInactive() throws {
        let mapping = try Self.member("nonisolated static func widgetAccess(", in: Self.managerSource())
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
                import Foundation
                import NodexCore
                enum SubscriptionManager {
                    \(mapping)
                }
                let date = Date(timeIntervalSinceReferenceDate: 5_000)
                func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL \\(message)") } }
                check(SubscriptionManager.widgetAccess(for: .lifetime) == .lifetime, "lifetime")
                check(SubscriptionManager.widgetAccess(for: .trial(endDate: date)) == .until(date), "trial expiry")
                check(
                    SubscriptionManager.widgetAccess(for: .legacySubscription(expirationDate: date)) == .until(date),
                    "legacy yearly expiry")
                check(SubscriptionManager.widgetAccess(for: .inactive) == .inactive, "inactive")
                // The expiry is exclusive: access is over at the verified date itself.
                check(SubscriptionManager.widgetAccess(for: .trial(endDate: date)).isActive(at: date) == false, "boundary")
                check(
                    SubscriptionManager.widgetAccess(for: .trial(endDate: date))
                        .isActive(at: date.addingTimeInterval(-1)), "before expiry")
                print("done")
                """,
            linkNodexCore: true)
        #expect(!output.contains("FAIL"), "\(output)")
        #expect(output.contains("done"), "\(output)")
    }

    @Test func everyRefreshPathPublishesThroughOneGuardedCall() throws {
        let source = SourceScan.stripCommentsAndStrings(try Self.managerSource())
        let refresh = try Self.member("func refreshStatus()", in: source)

        // One publisher, fed only by the pure mapping: no literal .lifetime, .inactive or .unknown.
        #expect(source.components(separatedBy: "HealthWidgetCacheWriter.shared.setAccess(").count == 2)
        #expect(refresh.contains("await HealthWidgetCacheWriter.shared.setAccess(Self.widgetAccess(for: snapshot.entitlement), sequence: generation)"))

        // After the resolution and after the superseded-refresh guard; after the Debug unlock
        // branch (which must not publish .lifetime); and nothing is published for an earlier attempt.
        let publish = try #require(refresh.range(of: "setAccess(")?.lowerBound)
        let resolve = try #require(refresh.range(of: "entitlementResolver.snapshot()")?.lowerBound)
        let guardGeneration = try #require(refresh.range(of: "guard generation == refreshGeneration else { return }")?.lowerBound)
        let devUnlock = try #require(refresh.range(of: "BuildGate.isDevUnlocked")?.lowerBound)
        #expect(devUnlock < resolve && resolve < guardGeneration && guardGeneration < publish)
        let devBranch = try Self.member("if BuildGate.isDevUnlocked", in: refresh)
        #expect(devBranch.contains("return") && !devBranch.contains("setAccess"))

        // Every way access can change ends in refreshStatus.
        for signature in [
            "func bootstrap()", "func completePurchase(", "func restore()",
            "func observeTransactionUpdates()", "func scheduleExpirationRefresh()",
        ] {
            #expect(try Self.member(signature, in: source).contains("refreshStatus()"), "\(signature)")
        }
        #expect(try Self.member("init(", in: source).contains("self.refreshStatus()"), "foreground refresh")
    }
}
