//
//  PaywallView.swift
//  Teslatlas
//
//  Subscription paywall overlay

import SwiftUI
import StoreKit

struct PaywallView: View {
    @Environment(SubscriptionManager.self) var subscriptionManager
    let onClose: () -> Void

    @State private var errorMessage: String?
    @State private var showingError = false

    private let privacyURL = URL(string: "https://magrathean.uk/teslatlas/privacy/")!
    private let termsURL = URL(string: "https://magrathean.uk/teslatlas/terms/")!

    private var product: Product? { subscriptionManager.product }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()

            VStack {
                Spacer(minLength: 24)

                paywallCard
                    .padding(.horizontal, 20)

                Spacer(minLength: 24)
            }
        }
        .task {
            await subscriptionManager.loadProduct()
        }
    }

    private var paywallCard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Teslatlas Premium")
                            .font(.title.bold())
                        Text(LocalizedStringKey("Unlock advanced battery, trips, and sync features."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 12) {
                    PaywallBenefitRow(icon: "battery.100percent.bolt", text: "Advanced battery health and charging insights")
                    PaywallBenefitRow(icon: "map.fill", text: "Trip insights and route visualisation")
                    PaywallBenefitRow(icon: "arrow.triangle.2.circlepath", text: "Local sync you control, LAN only")
                    PaywallBenefitRow(icon: "bolt.circle", text: "Offline access to recent history")
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(trialText)
                        .font(.headline)
                    Text(priceText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button(action: subscribe) {
                    Group {
                        if subscriptionManager.isLoading {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Text(LocalizedStringKey("Start free trial"))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(subscriptionManager.isLoading)

                // TESTING: Skip button
                Button("Skip for Testing") {
                    onClose()
                }
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
                .padding()
                .background(Color.red)
                .cornerRadius(12)

                Button(String(localized: "Restore purchase", locale: AppLocalization.locale)) {
                    restore()
                }
                .foregroundStyle(Color.accentColor)

                if showingError, let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            
                Text(LocalizedStringKey("Subscription unlocks battery, drives, and trips. Settings and connection setup are free."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            
                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedStringKey("Auto-renews yearly unless cancelled."))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        Link(LocalizedStringKey("Terms of Service"), destination: termsURL)
                        Link(LocalizedStringKey("Privacy Policy"), destination: privacyURL)
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.secondary)
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(12)
        }
    }

    private var trialText: String {
        if let offer = product?.subscription?.introductoryOffer {
            let unit = offer.period.unit.displayName(count: offer.period.value)
            return String(
                format: String(localized: "Free for %lld %@", locale: AppLocalization.locale),
                Int64(offer.period.value),
                unit
            )
        }
        return String(localized: "Free for 7 days", locale: AppLocalization.locale)
    }

    private var priceText: String {
        guard let product else { return String(localized: "Then £15/year", locale: AppLocalization.locale) }
        if let period = product.subscription?.subscriptionPeriod {
            let unit = period.unit.displayName(count: period.value)
            return String(
                format: String(localized: "Then %@ per %@", locale: AppLocalization.locale),
                product.displayPrice,
                unit
            )
        }
        return String(
            format: String(localized: "Then %@", locale: AppLocalization.locale),
            product.displayPrice
        )
    }

    private func subscribe() {
        Task {
            do {
                try await subscriptionManager.purchase()
            } catch {
                if let subscriptionError = error as? SubscriptionError {
                    if case .userCancelled = subscriptionError {
                        return
                    }
                }
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func restore() {
        Task {
            do {
                try await subscriptionManager.restore()
                if !subscriptionManager.isSubscribed {
                    errorMessage = String(localized: "No active subscription found", locale: AppLocalization.locale)
                    showingError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }
}

private struct PaywallBenefitRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 24, height: 24)
                .foregroundStyle(Color.accentColor)

            Text(LocalizedStringKey(text))
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }
}

private extension Product.SubscriptionPeriod.Unit {
    func displayName(count: Int) -> String {
        switch self {
        case .day: return count == 1 ? String(localized: "Day", locale: AppLocalization.locale) : String(localized: "Days", locale: AppLocalization.locale)
        case .week: return count == 1 ? String(localized: "Week", locale: AppLocalization.locale) : String(localized: "Weeks", locale: AppLocalization.locale)
        case .month: return count == 1 ? String(localized: "Month", locale: AppLocalization.locale) : String(localized: "Months", locale: AppLocalization.locale)
        case .year: return count == 1 ? String(localized: "Year", locale: AppLocalization.locale) : String(localized: "Years", locale: AppLocalization.locale)
        @unknown default: return String(localized: "Period", locale: AppLocalization.locale)
        }
    }
}

#Preview {
    PaywallView(onClose: {})
        .environment(SubscriptionManager.shared)
}
