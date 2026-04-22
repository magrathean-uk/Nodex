import Foundation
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
    func status(forProductIDs productIDSet: Set<String>) async -> SubscriptionManager.Status
}

struct StoreKitSubscriptionEntitlementResolver: SubscriptionEntitlementResolving {
    func status(forProductIDs productIDSet: Set<String>) async -> SubscriptionManager.Status {
        var matchingTransactions: [Transaction] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard productIDSet.contains(transaction.productID) else { continue }
            guard transaction.revocationDate == nil else { continue }
            if let expirationDate = transaction.expirationDate, expirationDate < Date() {
                continue
            }
            matchingTransactions.append(transaction)
        }

        guard let transaction = matchingTransactions.max(by: entitlementSort) else {
            return .inactive
        }

        if transaction.offer?.type == .introductory,
            let expirationDate = transaction.expirationDate
        {
            return .trial(endDate: expirationDate)
        }
        return .active(renewalDate: transaction.expirationDate)
    }

    private func entitlementSort(_ lhs: Transaction, _ rhs: Transaction) -> Bool {
        let lhsExpiry = lhs.expirationDate ?? .distantFuture
        let rhsExpiry = rhs.expirationDate ?? .distantFuture
        if lhsExpiry != rhsExpiry {
            return lhsExpiry < rhsExpiry
        }
        return lhs.purchaseDate < rhs.purchaseDate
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
