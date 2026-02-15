import StoreKit
import SwiftUI

/// Subscription paywall screen for Nodex
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss

    let onSubscribed: () -> Void

    @State private var errorMessage: String?
    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif
    private var product: Product? { subscriptionManager.product }
    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            // Header
            VStack(spacing: 12) {
                AppIconView(
                    size: 80,
                    cornerRadius: 18,
                    shadowRadius: 12,
                    shadowOffset: CGSize(width: 0, height: 6)
                )
                .onTapGesture {
                    handleDevTap()
                }

                Text("Nodex Premium")
                    .font(.title)
                    .fontWeight(.bold)
                    .onTapGesture {
                        handleDevTap()
                    }

                Text("Get unlimited access to all features")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let product {
                    Text("\(product.displayPrice)/year")
                        .font(.headline)
                        .foregroundStyle(.primary)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("Loading subscription…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            // Features included
            VStack(alignment: .leading, spacing: 12) {
                PaywallFeature(text: "Unlimited server monitoring")
                PaywallFeature(text: "Real-time metrics streaming")
                PaywallFeature(text: "Systemd service management")
                PaywallFeature(text: "Historical data retention")
                PaywallFeature(text: "Custom alert configuration")
                PaywallFeature(text: "All future updates")
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            // Pricing Card
            if let product {
                VStack(spacing: 8) {
                    // Trial badge
                    if let offer = product.subscription?.introductoryOffer {
                        Text(trialBadgeText(for: offer))
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color.green)
                            .clipShape(Capsule())
                    }

                    Text(priceLine(for: product))
                        .font(.title2)
                        .fontWeight(.semibold)

                    if product.subscription?.introductoryOffer != nil {
                        Text("Cancel anytime during trial")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color.gray.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
            }

            // Subscribe Button
            Button {
                Task {
                    do {
                        try await subscriptionManager.purchase()
                        if subscriptionManager.isSubscribed {
                            onSubscribed()
                        }
                    } catch {
                        if let subError = error as? SubscriptionError,
                            case .userCancelled = subError
                        {
                            return
                        }
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        VStack(spacing: 2) {
                            Text(hasTrial ? "Start Free Trial" : "Subscribe Now")
                            if let product {
                                Text(buttonSubtitle(for: product))
                                    .font(.caption)
                                    .opacity(0.85)
                            }
                        }
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(
                    LinearGradient(
                        colors: [DS.accent, DS.success],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(subscriptionManager.isLoading || product == nil)
            .padding(.horizontal, 24)

            // Restore Button
            Button("Restore Purchases") {
                Task {
                    do {
                        try await subscriptionManager.restore()
                        if subscriptionManager.isSubscribed {
                            onSubscribed()
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            // Legal Links
            HStack(spacing: 16) {
                if let termsURL {
                    Link("Terms of Service", destination: termsURL)
                }
                Text("•")
                    .foregroundStyle(.secondary)
                if let privacyURL {
                    Link("Privacy Policy", destination: privacyURL)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
        .background(DS.backgroundEnd)
        .alert(
            "Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Something went wrong.")
        }
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }

    private var hasTrial: Bool {
        product?.subscription?.introductoryOffer != nil
    }

    private func trialBadgeText(for offer: Product.SubscriptionOffer) -> String {
        let period = offer.period
        let label: String
        switch period.unit {
        case .week:
            label = "\(period.value * 7)-day free trial"
        case .day:
            label = "\(period.value)-day free trial"
        default:
            let unit = period.unit.displayName(count: period.value)
            label = "\(period.value) \(unit) free trial"
        }
        return label.uppercased()
    }

    private func priceLine(for product: Product) -> String {
        guard let period = product.subscription?.subscriptionPeriod else {
            return "\(product.displayPrice)/year"
        }
        let unit = period.unit.displayName(count: period.value)
        if period.unit == .year && period.value == 1 {
            return "\(product.displayPrice)/year"
        }
        return "\(product.displayPrice)/\(unit)"
    }

    private func buttonSubtitle(for product: Product) -> String {
        if hasTrial {
            return "then \(priceLine(for: product))"
        }
        return priceLine(for: product)
    }

    private func handleDevTap() {
        #if DEV_UNLOCK
            devTapCount += 1
            if devTapCount >= 5 {
                // Secret unlock
                UserDefaults.standard.set(true, forKey: BuildGate.devUnlockKey)

                // Refresh subscription status to pick up the change
                Task {
                    await subscriptionManager.refreshStatus()
                    // Force a check and callback
                    if subscriptionManager.isSubscribed {
                        onSubscribed()
                        dismiss()
                    }
                }
            }
        #endif
    }
}

// MARK: - Paywall Feature Row

private struct PaywallFeature: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.subheadline)
        }
    }
}
