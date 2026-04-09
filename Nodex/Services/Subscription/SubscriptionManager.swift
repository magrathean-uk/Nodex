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

    private static let defaultProductIDs = ["11"]

    private let productIDs: [String]
    private let productIDSet: Set<String>
    private var updatesTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?

    private init(productIDs: [String] = SubscriptionManager.resolveProductIDs()) {
        let resolved = productIDs.isEmpty ? Self.defaultProductIDs : productIDs
        self.productIDs = resolved
        self.productIDSet = Set(resolved)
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
                let products = try await Product.products(for: productIDs)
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
            status = .inactive
            return
        }

        if transaction.offer?.type == .introductory,
            let expirationDate = transaction.expirationDate
        {
            status = .trial(endDate: expirationDate)
        } else {
            status = .active(renewalDate: transaction.expirationDate)
        }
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

    private func resolvedProductForPurchase() async throws -> Product {
        if let cached = product {
            return cached
        }

        let products = try await Product.products(for: productIDs)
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

    private func entitlementSort(_ lhs: Transaction, _ rhs: Transaction) -> Bool {
        let lhsExpiry = lhs.expirationDate ?? .distantFuture
        let rhsExpiry = rhs.expirationDate ?? .distantFuture
        if lhsExpiry != rhsExpiry {
            return lhsExpiry < rhsExpiry
        }
        return lhs.purchaseDate < rhs.purchaseDate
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

    private static func resolveProductIDs() -> [String] {
        if let environmentIDs = Foundation.ProcessInfo.processInfo.environment["NODEX_SUBSCRIPTION_PRODUCT_IDS"] {
            let parsed = parseProductIDs(environmentIDs)
            if !parsed.isEmpty {
                return parsed
            }
        }

        if let override = UserDefaults.standard.array(forKey: "NodexSubscriptionProductIDs") as? [String],
            !override.isEmpty
        {
            return override.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        if let plistIDs = Bundle.main.object(forInfoDictionaryKey: "NodexSubscriptionProductIDs") as? [String],
            !plistIDs.isEmpty
        {
            return plistIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        if let plistCSV = Bundle.main.object(forInfoDictionaryKey: "NodexSubscriptionProductIDs") as? String {
            let parsed = parseProductIDs(plistCSV)
            if !parsed.isEmpty {
                return parsed
            }
        }

        return defaultProductIDs
    }

    private static func parseProductIDs(_ raw: String) -> [String] {
        raw
            .split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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
