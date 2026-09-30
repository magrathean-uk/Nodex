import Foundation
import Testing

struct FullAccessCommerceChecksTests {
    @Test
    func storeKitFixtureSeparatesNewPurchasesFromLegacyRestoreProducts() throws {
        let url = SourceHarness.repoFile("Nodex/App/Resources/Products.storekit")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let products = try #require(fixture["products"] as? [[String: Any]])
        let lifetime = try #require(products.first { $0["productID"] as? String == "com.magrathean.nodex.lifetime" })
        let trial = try #require(products.first { $0["productID"] as? String == "com.magrathean.nodex.trial7days" })
        let legacyLifetime = try #require(products.first { $0["productID"] as? String == "02" })
        #expect(lifetime["type"] as? String == "NonConsumable")
        #expect(lifetime["displayPrice"] as? String == "9.99")
        #expect(trial["type"] as? String == "NonConsumable")
        #expect(Decimal(string: try #require(trial["displayPrice"] as? String)) == .zero)
        #expect(trial["familyShareable"] as? Bool == false)
        #expect(trial["referenceName"] as? String == "7-day Trial")
        #expect(legacyLifetime["type"] as? String == "NonConsumable")
        let groups = try #require(fixture["subscriptionGroups"] as? [[String: Any]])
        let annual = try #require(groups.flatMap { $0["subscriptions"] as? [[String: Any]] ?? [] }
            .first { $0["productID"] as? String == "11" })
        #expect(annual["type"] as? String == "RecurringSubscription")
        #expect(annual["recurringSubscriptionPeriod"] as? String == "P1Y")
    }

    @Test
    func featureBridgeRejectsExpiredTrialsAndAnnualAccessBeforeRefresh() throws {
        let content = try String(contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/ContentGate.swift"), encoding: .utf8)
        let marker = "private extension SubscriptionManager.Status {"
        let start = try #require(content.range(of: marker)?.lowerBound)
        let bridge = String(content[start...])
        let result = try SourceHarness.run(sourceFiles: [], program: """
            import Foundation
            enum PremiumAccessStatus: Equatable { case unknown, active, trial, inactive }
            enum SubscriptionManager {
                enum Status { case unknown, active(renewalDate: Date?), trial(endDate: Date), inactive }
            }
            \(bridge)
            let past = Date().addingTimeInterval(-1)
            let future = Date().addingTimeInterval(60)
            precondition(SubscriptionManager.Status.trial(endDate: past).coreAccessStatus == .inactive)
            precondition(SubscriptionManager.Status.active(renewalDate: past).coreAccessStatus == .inactive)
            precondition(SubscriptionManager.Status.trial(endDate: future).coreAccessStatus == .trial)
            precondition(SubscriptionManager.Status.active(renewalDate: future).coreAccessStatus == .active)
            precondition(SubscriptionManager.Status.active(renewalDate: nil).coreAccessStatus == .active)
            precondition(SubscriptionManager.Status.unknown.coreAccessStatus == .unknown)
            print("PASS")
            """)
        #expect(result.contains("PASS"))
    }
}
