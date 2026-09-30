import Foundation
import Testing
@testable import NodexCore

struct FullAccessPurchasePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [[], ["11"], ["02"], ["unknown"], [FullAccessProductCatalog.trialProductID]])
    func retiredAndUnknownOverridesAlwaysResolveToLifetime(configured: [String]) {
        #expect(FullAccessProductCatalog.purchaseProductIDs(configured: configured) == [FullAccessProductCatalog.lifetimeProductID])
    }

    @Test(arguments: [FullAccessProductCatalog.lifetimeProductID, FullAccessProductCatalog.legacyLifetimeProductID])
    func lifetimeAndOldNonConsumableRestorePermanentAccess(productID: String) {
        let transaction = record(productID, isFamilyShared: true)
        #expect(evaluate([transaction]).entitlement == .lifetime)
        #expect(evaluate([transaction], at: now.addingTimeInterval(10 * 365 * 86_400)).entitlement == .lifetime)
    }

    @Test
    func lifetimeWinsOverTrialAndLegacyWithoutHidingLegacyRenewal() {
        let expiry = now.addingTimeInterval(86_400)
        let trial = record(FullAccessProductCatalog.trialProductID)
        let annual = record("11", productType: .autoRenewable, expirationDate: expiry)
        let snapshot = evaluate([trial, annual, record(FullAccessProductCatalog.lifetimeProductID)])
        #expect(snapshot.entitlement == .lifetime)
        #expect(snapshot.hasLegacySubscription)
        #expect(snapshot.legacySubscriptionExpirationDate == expiry)
        #expect(snapshot.hasUsedTrial)
    }

    @Test
    func trialGrantsExactlySevenDaysFromOriginalPurchase() {
        let original = now.addingTimeInterval(-FullAccessPurchasePolicy.trialDuration)
        let end = original.addingTimeInterval(7 * 24 * 60 * 60)
        let trial = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: original)
        #expect(evaluate([trial], at: end.addingTimeInterval(-0.001)).entitlement == .trial(endDate: end))
        #expect(evaluate([trial], at: end).entitlement == .inactive)
        #expect(evaluate([trial], at: end.addingTimeInterval(0.001)).entitlement == .inactive)
        #expect(evaluate([trial]).hasUsedTrial)
        #expect(evaluate([trial]).trialEndDate == end)
    }

    @Test
    func trialUsesElapsedTimeAcrossDaylightSavingChange() {
        // Seven 24-hour days, independent of the user's locale or calendar.
        let original = Date(timeIntervalSince1970: 1_793_000_000)
        let trial = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: original)
        let end = original.addingTimeInterval(604_800)
        #expect(evaluate([trial], at: original).trialEndDate == end)
        #expect(evaluate([trial], at: end).entitlement == .inactive)
    }

    @Test
    func restoringOrReinstallingCannotRestartConsumedTrial() {
        let original = now.addingTimeInterval(-30 * 86_400)
        let history = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: original)
        let restored = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: now)
        let snapshot = evaluate([restored], trialHistory: [history])
        #expect(snapshot.entitlement == .inactive)
        #expect(snapshot.hasUsedTrial)
        #expect(snapshot.trialEndDate == original.addingTimeInterval(604_800))
    }

    @Test
    func expiredHistoryAloneNeverGrantsAccessButRemembersRedemption() {
        let trial = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: now.addingTimeInterval(-604_801))
        let snapshot = evaluate([], trialHistory: [trial])
        #expect(snapshot.entitlement == .inactive)
        #expect(snapshot.hasUsedTrial)
    }

    @Test
    func revokedTrialHasNoAccessAndCannotBeRedeemedAgain() {
        let trial = record(FullAccessProductCatalog.trialProductID, isRevoked: true)
        let snapshot = evaluate([trial], trialHistory: [trial])
        #expect(snapshot.entitlement == .inactive)
        #expect(snapshot.hasUsedTrial)
    }

    @Test
    func unverifiedAndFamilySharedTrialsAreIgnored() {
        for trial in [
            record(FullAccessProductCatalog.trialProductID, isVerified: false),
            record(FullAccessProductCatalog.trialProductID, isFamilyShared: true)
        ] {
            let snapshot = evaluate([trial], trialHistory: [trial])
            #expect(snapshot.entitlement == .inactive)
            #expect(!snapshot.hasUsedTrial)
            #expect(snapshot.trialEndDate == nil)
        }
    }

    @Test
    func futureTrialDateDoesNotGrantAccess() {
        let trial = record(FullAccessProductCatalog.trialProductID, originalPurchaseDate: now.addingTimeInterval(1))
        #expect(evaluate([trial]).entitlement == .inactive)
    }

    @Test
    func lifetimeRevocationFallsBackToStillValidTrial() {
        let trial = record(FullAccessProductCatalog.trialProductID)
        let lifetime = record(FullAccessProductCatalog.lifetimeProductID, isRevoked: true)
        #expect(evaluate([lifetime, trial]).entitlement == .trial(endDate: now.addingTimeInterval(604_800)))
    }

    @Test
    func unverifiedOrRevokedLifetimeCannotGrantPermanentAccess() {
        for id in [FullAccessProductCatalog.lifetimeProductID, "02"] {
            #expect(evaluate([record(id, isVerified: false)]).entitlement == .inactive)
            #expect(evaluate([record(id, isRevoked: true)]).entitlement == .inactive)
        }
    }

    @Test
    func legacyYearlyPreservesPaidAccessOnlyThroughAppleExpiry() {
        let expiry = now.addingTimeInterval(3_600)
        let annual = record("11", productType: .autoRenewable, expirationDate: expiry, isFamilyShared: true)
        #expect(evaluate([annual]).entitlement == .legacySubscription(expirationDate: expiry))
        #expect(evaluate([annual], at: expiry).entitlement == .inactive)
        #expect(!evaluate([annual], at: expiry).hasLegacySubscription)
    }

    @Test
    func legacyYearlyFailsClosedWithoutExpiryOrVerification() {
        let expiry = now.addingTimeInterval(3_600)
        let records = [
            record("11", productType: .autoRenewable),
            record("11", productType: .autoRenewable, expirationDate: expiry, isRevoked: true),
            record("11", productType: .autoRenewable, expirationDate: expiry, isVerified: false)
        ]
        for annual in records {
            #expect(evaluate([annual]).entitlement == .inactive)
            #expect(!evaluate([annual]).hasLegacySubscription)
        }
    }

    @Test
    func legacyFreeTrialUsesAppleExpiryAndDoesNotConsumeNewTrial() {
        let expiry = now.addingTimeInterval(3_600)
        let trial = record("11", productType: .autoRenewable, expirationDate: expiry, isFreeTrial: true)
        let snapshot = evaluate([trial])
        #expect(snapshot.entitlement == .trial(endDate: expiry))
        #expect(snapshot.hasLegacySubscription)
        #expect(!snapshot.hasUsedTrial)
        #expect(evaluate([trial], at: expiry).entitlement == .inactive)
    }

    @Test
    func paidLegacySubscriptionWinsOverNewFreeTrial() {
        let expiry = now.addingTimeInterval(3_600)
        let annual = record("11", productType: .autoRenewable, expirationDate: expiry)
        let trial = record(FullAccessProductCatalog.trialProductID)
        #expect(evaluate([trial, annual]).entitlement == .legacySubscription(expirationDate: expiry))
    }

    @Test
    func wrongProductTypesAndUnknownProductsCannotGrantAccess() {
        let records = [
            record(FullAccessProductCatalog.lifetimeProductID, productType: .autoRenewable),
            record(FullAccessProductCatalog.trialProductID, productType: .autoRenewable),
            record("02", productType: .autoRenewable),
            record("11", expirationDate: now.addingTimeInterval(3_600)),
            record("unrelated")
        ]
        #expect(evaluate(records).entitlement == .inactive)
        #expect(!evaluate(records).hasUsedTrial)
    }

    private func evaluate(
        _ current: [FullAccessTransaction],
        trialHistory: [FullAccessTransaction] = [],
        at date: Date? = nil
    ) -> FullAccessEntitlementSnapshot {
        FullAccessPurchasePolicy.evaluate(currentTransactions: current, trialHistory: trialHistory, now: date ?? now)
    }

    private func record(
        _ productID: String,
        productType: FullAccessProductType = .nonConsumable,
        originalPurchaseDate: Date? = nil,
        expirationDate: Date? = nil,
        isVerified: Bool = true,
        isRevoked: Bool = false,
        isFamilyShared: Bool = false,
        isFreeTrial: Bool = false
    ) -> FullAccessTransaction {
        FullAccessTransaction(
            productID: productID,
            productType: productType,
            originalPurchaseDate: originalPurchaseDate ?? now,
            expirationDate: expirationDate,
            isVerified: isVerified,
            isRevoked: isRevoked,
            isFamilyShared: isFamilyShared,
            isFreeTrial: isFreeTrial
        )
    }
}
