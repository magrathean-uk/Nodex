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
    @Published private(set) var didResolveInitialState = false

    private let productIDs: [String]
    private let productIDSet: Set<String>
    private let productResolver: any SubscriptionProductResolving
    private let entitlementResolver: any SubscriptionEntitlementResolving
    private let storeSyncer: any SubscriptionStoreSyncing
    private var updatesTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?

    init(
        productIDs: [String] = SubscriptionProductIDSource.resolve(),
        productResolver: any SubscriptionProductResolving = StoreKitSubscriptionProductResolver(),
        entitlementResolver: any SubscriptionEntitlementResolving = StoreKitSubscriptionEntitlementResolver(),
        storeSyncer: any SubscriptionStoreSyncing = StoreKitSubscriptionStoreSyncer()
    ) {
        let resolved = productIDs.isEmpty ? SubscriptionProductIDSource.defaultProductIDs : productIDs
        self.productIDs = resolved
        self.productIDSet = Set(resolved)
        self.productResolver = productResolver
        self.entitlementResolver = entitlementResolver
        self.storeSyncer = storeSyncer
        updatesTask = observeTransactionUpdates()
    }

    deinit {
        updatesTask?.cancel()
        bootstrapTask?.cancel()
    }

    func bootstrap() async {
        if didResolveInitialState {
            return
        }
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }

        let task = Task { @MainActor in
            defer {
                self.didResolveInitialState = true
                self.bootstrapTask = nil
            }
            await self.loadProduct()
            await self.refreshStatus()
        }
        bootstrapTask = task
        await task.value
    }

    func loadProduct() async {
        if product != nil, loadError == nil {
            return
        }

        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            do {
                let products = try await productResolver.products(for: productIDs)
                if let loaded = preferredProduct(from: products) {
                    product = loaded
                    loadError = nil
                    return
                }
            } catch {
                if attempt < maxAttempts {
                    try? await Task.sleep(for: .seconds(Double(attempt) * 2))
                    continue
                }
                loadError = error.localizedDescription
                return
            }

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

        status = await entitlementResolver.status(forProductIDs: productIDSet)
    }

    func purchase() async throws {
        isLoading = true
        defer { isLoading = false }

        let resolvedProduct = try await resolvedProductForPurchase()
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

        try await storeSyncer.sync()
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

    private func resolvedProductForPurchase() async throws -> Product {
        if let cached = product {
            return cached
        }

        let products = try await productResolver.products(for: productIDs)
        guard let loaded = preferredProduct(from: products) else {
            throw SubscriptionError.productNotFound
        }
        product = loaded
        loadError = nil
        return loaded
    }

    private func preferredProduct(from products: [Product]) -> Product? {
        for id in productIDs {
            if let match = products.first(where: { $0.id == id }) {
                return match
            }
        }
        return products.first(where: { $0.type == .autoRenewable }) ?? products.first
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
        Task(priority: .background) { [weak self] in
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
