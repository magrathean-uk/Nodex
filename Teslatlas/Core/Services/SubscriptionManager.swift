//
//  SubscriptionManager.swift
//  Teslatlas
//
//  StoreKit 2 subscription manager

import Foundation
import StoreKit

@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()
    
    enum Status: Equatable {
        case unknown
        case active(renewalDate: Date?)
        case trial(endDate: Date)
        case inactive
    }
    
    private(set) var status: Status = .unknown
    private(set) var isLoading = false
    private(set) var product: Product?
    
    private let productId = "com.teslatlas.yearly"
    
    private init() {
        Task {
            await loadProduct()
            await refreshStatus()
        }
    }

    func loadProduct() async {
        if product != nil { return }
        product = try? await Product.products(for: [productId]).first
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
        
        // Check if it's a trial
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
    
    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw SubscriptionError.unverified
        case .verified(let safe):
            return safe
        }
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
            return String(localized: "Subscription product not found", locale: AppLocalization.locale)
        case .userCancelled:
            return String(localized: "Purchase was cancelled", locale: AppLocalization.locale)
        case .pending:
            return String(localized: "Purchase is pending approval", locale: AppLocalization.locale)
        case .unverified:
            return String(localized: "Could not verify purchase", locale: AppLocalization.locale)
        case .unknown:
            return String(localized: "An unknown error occurred", locale: AppLocalization.locale)
        }
    }
}
