import StoreKit
import SwiftUI

/// Subscription paywall screen — matches Teslamate design pattern
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss

    let onSubscribed: () -> Void
    var onDemoMode: (() -> Void)? = nil

    @State private var errorMessage: String?
    @State private var showingError = false
    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif

    private var product: Product? { subscriptionManager.product }
    private var hasFreeTrial: Bool {
        product?.subscription?.introductoryOffer?.paymentMode == .freeTrial
    }
    private var recurringPriceText: String? {
        guard let product else { return nil }
        guard let period = product.subscription?.subscriptionPeriod else {
            return product.displayPrice
        }
        return "\(product.displayPrice) / \(periodDescription(period))"
    }
    private var freeTrialText: String? {
        guard hasFreeTrial,
              let offerPeriod = product?.subscription?.introductoryOffer?.period
        else { return nil }
        return "\(periodDescription(offerPeriod)) free trial"
    }

    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")!
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")!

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
                .onTapGesture { handleDevTap() }

                Text("Nodex Premium")
                    .font(.title)
                    .fontWeight(.bold)
                    .onTapGesture { handleDevTap() }

                Text("Get unlimited access to all features")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let recurringPriceText {
                    Text(recurringPriceText)
                        .font(.headline)
                        .foregroundStyle(.primary)
                } else if let loadError = subscriptionManager.loadError {
                    VStack(spacing: 8) {
                        Text("Unable to load subscription")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Tap to retry") {
                            Task { await subscriptionManager.loadProduct() }
                        }
                        .font(.caption)
                        .foregroundStyle(.blue)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("Loading...")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            // Features
            VStack(alignment: .leading, spacing: 12) {
                PaywallFeature(text: "Unlimited server monitoring")
                PaywallFeature(text: "Real-time metrics & streaming")
                PaywallFeature(text: "Service management & controls")
                PaywallFeature(text: "Alerts & log analysis")
                PaywallFeature(text: "All future updates")
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            // Free trial info box
            if let freeTrialText, let recurringPriceText {
                VStack(spacing: 8) {
                    Text(freeTrialText.uppercased())
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Color.green)
                        .clipShape(Capsule())

                    Text("Then \(recurringPriceText). Cancel anytime in Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
            }

            // Subscribe button
            Button {
                subscribe()
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Text(hasFreeTrial ? "Start free trial" : "Subscribe Now")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(subscriptionManager.isLoading || product == nil)
            .padding(.horizontal, 24)

            // Restore
            Button("Restore Purchases") {
                restore()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            // Demo
            if let onDemoMode {
                Button {
                    onDemoMode()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle.fill")
                            .font(.body)
                        Text("Try Demo Instead")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                }
            }

            // Error
            if showingError, let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 24)
            }

            // Legal
            HStack(spacing: 16) {
                Link("Terms of Service", destination: termsURL)
                Text("•")
                    .foregroundStyle(.secondary)
                Link("Privacy Policy", destination: privacyURL)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemBackground))
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }

    private func subscribe() {
        Task {
            do {
                try await subscriptionManager.purchase()
                if subscriptionManager.isSubscribed {
                    onSubscribed()
                }
            } catch {
                if let subscriptionError = error as? SubscriptionError,
                   case .userCancelled = subscriptionError
                {
                    return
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
                if subscriptionManager.isSubscribed {
                    onSubscribed()
                } else {
                    errorMessage = "No active subscription found"
                    showingError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func periodDescription(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .day:
            return period.value == 1 ? "day" : "\(period.value) days"
        case .week:
            return period.value == 1 ? "week" : "\(period.value) weeks"
        case .month:
            return period.value == 1 ? "month" : "\(period.value) months"
        case .year:
            return period.value == 1 ? "year" : "\(period.value) years"
        @unknown default:
            return "period"
        }
    }

    private func handleDevTap() {
        #if DEV_UNLOCK
            devTapCount += 1
            if devTapCount >= 5 {
                UserDefaults.standard.set(true, forKey: BuildGate.devUnlockKey)
                Task {
                    await subscriptionManager.refreshStatus()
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
