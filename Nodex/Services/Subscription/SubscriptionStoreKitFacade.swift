import Foundation
import NodexCore
import StoreKit

protocol SubscriptionProductResolving {
    func products(for productIDs: [String]) async throws -> [Product]
}

struct StoreKitSubscriptionProductResolver: SubscriptionProductResolving {
    func products(for productIDs: [String]) async throws -> [Product] {
        try await Product.products(for: productIDs)
    }
}

protocol SubscriptionEntitlementResolving {
    func snapshot() async -> FullAccessEntitlementSnapshot
}

struct StoreKitSubscriptionEntitlementResolver: SubscriptionEntitlementResolving {
    func snapshot() async -> FullAccessEntitlementSnapshot {
        var currentTransactions: [FullAccessTransaction] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard FullAccessProductCatalog.entitlementProductIDs.contains(transaction.productID) else { continue }
            currentTransactions.append(record(transaction))
        }

        // Non-consumables remain in history after trial expiry or revocation. Use the original
        // purchase date so neither restoring nor reinstalling grants a second trial.
        var trialHistory: [FullAccessTransaction] = []
        for await result in Transaction.all {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.productID == FullAccessProductCatalog.trialProductID else { continue }
            trialHistory.append(record(transaction))
        }

        return FullAccessPurchasePolicy.evaluate(
            currentTransactions: currentTransactions,
            trialHistory: trialHistory,
            now: Date()
        )
    }

    private func record(_ transaction: Transaction) -> FullAccessTransaction {
        let productType: FullAccessProductType
        switch transaction.productType {
        case .nonConsumable: productType = .nonConsumable
        case .autoRenewable: productType = .autoRenewable
        default: productType = .other
        }
        return FullAccessTransaction(
            productID: transaction.productID,
            productType: productType,
            originalPurchaseDate: transaction.originalPurchaseDate,
            expirationDate: transaction.expirationDate,
            isRevoked: transaction.revocationDate != nil,
            isFamilyShared: transaction.ownershipType == .familyShared,
            isFreeTrial: transaction.offer?.paymentMode == .freeTrial
        )
    }
}

protocol SubscriptionStoreSyncing {
    func sync() async throws
}

struct StoreKitSubscriptionStoreSyncer: SubscriptionStoreSyncing {
    func sync() async throws {
        try await AppStore.sync()
    }
}
