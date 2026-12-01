import Combine
import Foundation
import NodexCore
import StoreKit
import UIKit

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
    @Published private(set) var trialProduct: Product?
    @Published private(set) var loadError: String?
    @Published private(set) var trialLoadError: String?
    @Published private(set) var didResolveInitialState = false
    @Published private(set) var hasUsedTrial = false
    @Published private(set) var trialEndDate: Date?
    @Published private(set) var hasLegacySubscription = false

    private let productIDs: [String]
    private let productResolver: any SubscriptionProductResolving
    private let entitlementResolver: any SubscriptionEntitlementResolving
    private let storeSyncer: any SubscriptionStoreSyncing
    private var updatesTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?
    private var expirationTask: Task<Void, Never>?
    private var foregroundObserver: AnyCancellable?
    private var legacySubscriptionExpirationDate: Date?
    private var refreshGeneration = 0

    init(
        productIDs: [String] = SubscriptionProductIDSource.resolve(),
        productResolver: any SubscriptionProductResolving = StoreKitSubscriptionProductResolver(),
        entitlementResolver: any SubscriptionEntitlementResolving = StoreKitSubscriptionEntitlementResolver(),
        storeSyncer: any SubscriptionStoreSyncing = StoreKitSubscriptionStoreSyncer()
    ) {
        self.productIDs = FullAccessProductCatalog.purchaseProductIDs(configured: productIDs)
        self.productResolver = productResolver
        self.entitlementResolver = entitlementResolver
        self.storeSyncer = storeSyncer
        updatesTask = observeTransactionUpdates()
        foregroundObserver = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.didResolveInitialState else { return }
                    await self.refreshStatus()
                }
            }
    }

    deinit {
        updatesTask?.cancel()
        bootstrapTask?.cancel()
        expirationTask?.cancel()
    }

    func bootstrap() async {
        if didResolveInitialState { return }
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
        if product != nil, loadError == nil { return }
        await loadCatalog()
    }

    func loadTrialProduct() async {
        if trialProduct != nil, trialLoadError == nil { return }
        await loadCatalog()
    }

    private func loadCatalog() async {
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            do {
                let products = try await productResolver.products(
                    for: productIDs + [FullAccessProductCatalog.trialProductID]
                )
                product = preferredProduct(from: products)
                trialProduct = products.first(where: isFreeTrialProduct)
                loadError = product == nil ? "Full Access could not be loaded. Please check your connection and try again." : nil
                trialLoadError = trialProduct == nil ? "The 7-day trial could not be loaded. Please check your connection and try again." : nil
                if product != nil, trialProduct != nil { return }
            } catch {
                if product == nil { loadError = error.localizedDescription }
                if trialProduct == nil { trialLoadError = error.localizedDescription }
            }
            if attempt < maxAttempts {
                do {
                    try await Task.sleep(for: .seconds(Double(attempt) * 2))
                } catch {
                    return
                }
            }
        }
    }

    func refreshStatus() async {
        enforceExpiration()
        if BuildGate.isDevUnlocked {
            status = .active(renewalDate: nil)
            return
        }

        refreshGeneration += 1
        let generation = refreshGeneration
        let snapshot = await entitlementResolver.snapshot()
        guard generation == refreshGeneration else { return }
        hasUsedTrial = snapshot.hasUsedTrial
        trialEndDate = snapshot.trialEndDate
        legacySubscriptionExpirationDate = snapshot.legacySubscriptionExpirationDate
        hasLegacySubscription = snapshot.hasLegacySubscription
        switch snapshot.entitlement {
        case .inactive: status = .inactive
        case .lifetime: status = .active(renewalDate: nil)
        case .trial(let endDate): status = .trial(endDate: endDate)
        case .legacySubscription(let expirationDate): status = .active(renewalDate: expirationDate)
        }
        enforceExpiration()
        scheduleExpirationRefresh()
        // Last statement, after the superseded-refresh guard, so only the newest verified
        // resolution is published. The Debug unlock returns above and never publishes.
        await HealthWidgetCacheWriter.shared.setAccess(Self.widgetAccess(for: snapshot.entitlement), sequence: generation)
    }

    /// What the widget cache (D104) learns from a resolved entitlement. A lifetime purchase
    /// is permanent; a trial or legacy yearly subscription lasts until its verified expiry.
    /// A failed or superseded resolution never reaches this function, so the cache keeps its
    /// last value and a StoreKit error cannot publish `.inactive`.
    nonisolated static func widgetAccess(for entitlement: FullAccessEntitlement) -> HealthWidgetAccess {
        switch entitlement {
        case .inactive: return .inactive
        case .lifetime: return .lifetime
        case .trial(let endDate): return .until(endDate)
        case .legacySubscription(let expirationDate): return .until(expirationDate)
        }
    }

    func purchase() async throws {
        guard !isLoading else { throw SubscriptionError.purchaseInProgress }
        isLoading = true
        defer { isLoading = false }

        let resolvedProduct = try await resolvedProductForPurchase()
        try await completePurchase(of: resolvedProduct)
    }

    func startTrial() async throws {
        guard !isLoading else { throw SubscriptionError.purchaseInProgress }
        isLoading = true
        defer { isLoading = false }

        await bootstrap()
        await refreshStatus()
        guard !hasUsedTrial else { throw SubscriptionError.trialAlreadyUsed }
        guard canStartTrial else { throw SubscriptionError.alreadyUnlocked }
        let resolvedProduct = try await resolvedTrialProduct()
        try await completePurchase(of: resolvedProduct)
    }

    private func completePurchase(of product: Product) async throws {
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            let transaction = try checkVerified(verification)
            await transaction.finish()
            await refreshStatus()
        case .userCancelled: throw SubscriptionError.userCancelled
        case .pending: throw SubscriptionError.pending
        @unknown default: throw SubscriptionError.unknown
        }
    }

    func restore() async throws {
        guard !isLoading else { throw SubscriptionError.purchaseInProgress }
        isLoading = true
        defer { isLoading = false }

        try await storeSyncer.sync()
        await refreshStatus()
    }

    var canStartTrial: Bool {
        didResolveInitialState && !hasUsedTrial && !isSubscribed
    }

    var isSubscribed: Bool {
        if BuildGate.isDevUnlocked { return true }
        switch status {
        case .active(let renewalDate): return renewalDate.map { $0 > Date() } ?? true
        case .trial(let endDate): return endDate > Date()
        case .unknown, .inactive: return false
        }
    }

    private func resolvedProductForPurchase() async throws -> Product {
        if let cached = product, preferredProduct(from: [cached]) != nil { return cached }
        let products = try await productResolver.products(for: productIDs)
        guard let loaded = preferredProduct(from: products) else { throw SubscriptionError.productNotFound }
        product = loaded
        loadError = nil
        return loaded
    }

    private func resolvedTrialProduct() async throws -> Product {
        if let cached = trialProduct, isFreeTrialProduct(cached) { return cached }
        let products = try await productResolver.products(for: [FullAccessProductCatalog.trialProductID])
        guard let loaded = products.first(where: isFreeTrialProduct) else { throw SubscriptionError.trialUnavailable }
        trialProduct = loaded
        trialLoadError = nil
        return loaded
    }

    private func preferredProduct(from products: [Product]) -> Product? {
        products.first {
            $0.id == FullAccessProductCatalog.lifetimeProductID && $0.type == .nonConsumable
        }
    }

    private func isFreeTrialProduct(_ product: Product) -> Bool {
        product.id == FullAccessProductCatalog.trialProductID
            && product.type == .nonConsumable
            && product.price == .zero
    }

    private func enforceExpiration() {
        let now = Date()
        switch status {
        case .active(let renewalDate) where renewalDate.map({ $0 <= now }) == true:
            status = .inactive
        case .trial(let endDate) where endDate <= now:
            status = .inactive
        default: break
        }
        if let legacySubscriptionExpirationDate, legacySubscriptionExpirationDate <= now {
            hasLegacySubscription = false
        }
    }

    private func scheduleExpirationRefresh() {
        expirationTask?.cancel()
        var expirationDates = [legacySubscriptionExpirationDate].compactMap { $0 }
        switch status {
        case .active(let renewalDate):
            if let renewalDate { expirationDates.append(renewalDate) }
        case .trial(let endDate): expirationDates.append(endDate)
        default: break
        }
        guard let expiration = expirationDates.filter({ $0 > Date() }).min() else { return }
        expirationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow)))
            } catch {
                return
            }
            await self?.refreshStatus()
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified: throw SubscriptionError.unverified
        case .verified(let safe): return safe
        }
    }

    private func observeTransactionUpdates() -> Task<Void, Never> {
        Task(priority: .background) { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = result,
                    FullAccessProductCatalog.entitlementProductIDs.contains(transaction.productID)
                {
                    await transaction.finish()
                }
                await self.refreshStatus()
            }
        }
    }
}

enum SubscriptionError: LocalizedError {
    case productNotFound
    case trialUnavailable
    case trialAlreadyUsed
    case alreadyUnlocked
    case purchaseInProgress
    case userCancelled
    case pending
    case unverified
    case unknown

    var errorDescription: String? {
        switch self {
        case .productNotFound: return "Full Access product not found"
        case .trialUnavailable: return "The free 7-day trial is unavailable"
        case .trialAlreadyUsed: return "Your 7-day trial has already been used. Restore Purchases to check existing access."
        case .alreadyUnlocked: return "You already have Full Access"
        case .purchaseInProgress: return "A purchase is already in progress"
        case .userCancelled: return "Purchase was cancelled"
        case .pending: return "Purchase is pending approval"
        case .unverified: return "Could not verify purchase"
        case .unknown: return "An unknown error occurred"
        }
    }
}
