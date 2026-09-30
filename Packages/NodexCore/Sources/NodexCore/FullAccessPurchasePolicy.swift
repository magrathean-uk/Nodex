import Foundation

public enum FullAccessProductCatalog {
    public static let lifetimeProductID = "com.magrathean.nodex.lifetime"
    public static let trialProductID = "com.magrathean.nodex.trial7days"
    public static let legacyLifetimeProductID = "02"
    public static let legacySubscriptionProductID = "11"

    public static let entitlementProductIDs: Set<String> = [
        lifetimeProductID, trialProductID, legacyLifetimeProductID, legacySubscriptionProductID
    ]

    /// Existing overrides can name retired subscriptions. Every sale now resolves to lifetime.
    public static func purchaseProductIDs(configured: [String]) -> [String] {
        [lifetimeProductID]
    }
}

public enum FullAccessProductType: Equatable, Sendable {
    case nonConsumable
    case autoRenewable
    case other
}

public struct FullAccessTransaction: Equatable, Sendable {
    public let productID: String
    public let productType: FullAccessProductType
    public let originalPurchaseDate: Date
    public let expirationDate: Date?
    public let isVerified: Bool
    public let isRevoked: Bool
    public let isFamilyShared: Bool
    public let isFreeTrial: Bool

    public init(
        productID: String,
        productType: FullAccessProductType,
        originalPurchaseDate: Date,
        expirationDate: Date? = nil,
        isVerified: Bool = true,
        isRevoked: Bool = false,
        isFamilyShared: Bool = false,
        isFreeTrial: Bool = false
    ) {
        self.productID = productID
        self.productType = productType
        self.originalPurchaseDate = originalPurchaseDate
        self.expirationDate = expirationDate
        self.isVerified = isVerified
        self.isRevoked = isRevoked
        self.isFamilyShared = isFamilyShared
        self.isFreeTrial = isFreeTrial
    }
}

public enum FullAccessEntitlement: Equatable, Sendable {
    case inactive
    case lifetime
    case trial(endDate: Date)
    case legacySubscription(expirationDate: Date)
}

public struct FullAccessEntitlementSnapshot: Equatable, Sendable {
    public let entitlement: FullAccessEntitlement
    public let hasUsedTrial: Bool
    public let trialEndDate: Date?
    public let legacySubscriptionExpirationDate: Date?

    public var hasLegacySubscription: Bool { legacySubscriptionExpirationDate != nil }
}

public enum FullAccessPurchasePolicy {
    public static let trialDuration: TimeInterval = 7 * 24 * 60 * 60

    public static func evaluate(
        currentTransactions: [FullAccessTransaction],
        trialHistory: [FullAccessTransaction],
        now: Date
    ) -> FullAccessEntitlementSnapshot {
        let trialRecords = (trialHistory + currentTransactions).filter(isVerifiedTrial)
        let trialStartDate = trialRecords.map(\.originalPurchaseDate).min()
        let trialEndDate = trialStartDate?.addingTimeInterval(trialDuration)
        let current = currentTransactions.filter { $0.isVerified && !$0.isRevoked }

        let legacy = current.filter {
            $0.productID == FullAccessProductCatalog.legacySubscriptionProductID
                && $0.productType == .autoRenewable
                && $0.originalPurchaseDate <= now
                && ($0.expirationDate.map { $0 > now } ?? false)
        }
        let legacyExpirationDate = legacy.compactMap(\.expirationDate).max()
        let entitlement: FullAccessEntitlement
        if current.contains(where: {
            ($0.productID == FullAccessProductCatalog.lifetimeProductID
                || $0.productID == FullAccessProductCatalog.legacyLifetimeProductID)
                && $0.productType == .nonConsumable
                && $0.originalPurchaseDate <= now
        }) {
            entitlement = .lifetime
        } else if let paidLegacyExpiry = legacy.filter({ !$0.isFreeTrial })
            .compactMap(\.expirationDate).max()
        {
            entitlement = .legacySubscription(expirationDate: paidLegacyExpiry)
        } else {
            var trialExpirations = legacy.compactMap(\.expirationDate)
            if let trialStartDate, let trialEndDate,
                trialStartDate <= now, trialEndDate > now,
                current.contains(where: isVerifiedTrial)
            {
                trialExpirations.append(trialEndDate)
            }
            if let expiry = trialExpirations.max() {
                entitlement = .trial(endDate: expiry)
            } else {
                entitlement = .inactive
            }
        }

        return FullAccessEntitlementSnapshot(
            entitlement: entitlement,
            hasUsedTrial: trialStartDate != nil,
            trialEndDate: trialEndDate,
            legacySubscriptionExpirationDate: legacyExpirationDate
        )
    }

    private static func isVerifiedTrial(_ transaction: FullAccessTransaction) -> Bool {
        transaction.isVerified
            && transaction.productID == FullAccessProductCatalog.trialProductID
            && transaction.productType == .nonConsumable
            && !transaction.isFamilyShared
    }
}
