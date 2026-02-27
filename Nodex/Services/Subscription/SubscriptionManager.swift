import Combine
import Foundation
import StoreKit

@MainActor
final class SubscriptionManager: ObservableObject {
    static let shared = SubscriptionManager()

    enum Status: Equatable {
        case unknown
        case active(renewalDate: Date?)
        case trial(endDate: Date)
        case inactive
    }

    @Published private(set) var status: Status = .unknown
    @Published private(set) var isLoading = false
    @Published private(set) var product: Product?
    @Published private(set) var loadError: String?

    private let productId = "02"
    private var updatesTask: Task<Void, Never>?

    private init() {
        updatesTask = observeTransactionUpdates()
    }

    deinit {
        updatesTask?.cancel()
    }

    func loadProduct() async {
        if product != nil { return }
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            do {
                if let loaded = try await Product.products(for: [productId]).first {
                    product = loaded
                    loadError = nil
                    return
                }
                // StoreKit returned no products (no throw) — treat as retryable failure
            } catch {
                // StoreKit threw an error
                if attempt < maxAttempts {
                    try? await Task.sleep(for: .seconds(Double(attempt) * 2))
                    continue
                }
                loadError = error.localizedDescription
                return
            }
            // Reached here: empty product list, retry with backoff
            if attempt < maxAttempts {
                try? await Task.sleep(for: .seconds(Double(attempt) * 2))
            } else {
                loadError = "Subscription product could not be loaded. Please check your connection and try again."
            }
        }
    }

    func refreshStatus() async {
        if BuildGate.isDevUnlocked {
            status = .active(renewalDate: nil)
            return
        }

        var verifiedTransaction: Transaction?
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == productId {
                verifiedTransaction = transaction
                break
            }
        }

        guard let transaction = verifiedTransaction else {
            status = .inactive
            return
        }

        if transaction.offer?.type == .introductory {
            if let expirationDate = transaction.expirationDate {
                status = .trial(endDate: expirationDate)
            } else {
                status = .active(renewalDate: nil)
            }
        } else {
            status = .active(renewalDate: transaction.expirationDate)
        }
    }

    func purchase() async throws {
        isLoading = true
        defer { isLoading = false }

        let resolvedProduct: Product
        if let cached = product {
            resolvedProduct = cached
        } else if let loaded = try await Product.products(for: [productId]).first {
            product = loaded
            resolvedProduct = loaded
        } else {
            throw SubscriptionError.productNotFound
        }

        let result = try await resolvedProduct.purchase()

        switch result {
        case .success(let verification):
            let transaction = try checkVerified(verification)
            await transaction.finish()
            await refreshStatus()

        case .userCancelled:
            throw SubscriptionError.userCancelled

        case .pending:
            throw SubscriptionError.pending

        @unknown default:
            throw SubscriptionError.unknown
        }
    }

    func restore() async throws {
        isLoading = true
        defer { isLoading = false }

        try await AppStore.sync()
        await refreshStatus()
    }

    var isSubscribed: Bool {
        if BuildGate.isDevUnlocked { return true }
        switch status {
        case .active, .trial:
            return true
        case .unknown, .inactive:
            return false
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw SubscriptionError.unverified
        case .verified(let safe):
            return safe
        }
    }

    private func observeTransactionUpdates() -> Task<Void, Never> {
        Task.detached(priority: .background) { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }

                if case .verified(let transaction) = result {
                    await transaction.finish()
                }

                await self.refreshStatus()
            }
        }
    }
}

enum SubscriptionError: LocalizedError {
    case productNotFound
    case userCancelled
    case pending
    case unverified
    case unknown

    var errorDescription: String? {
        switch self {
        case .productNotFound:
            return "Subscription product not found"
        case .userCancelled:
            return "Purchase was cancelled"
        case .pending:
            return "Purchase is pending approval"
        case .unverified:
            return "Could not verify purchase"
        case .unknown:
            return "An unknown error occurred"
        }
    }
}
