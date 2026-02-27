import StoreKit
import SwiftUI

/// Subscription paywall screen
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
        guard let period = product.subscription?.subscriptionPeriod else { return product.displayPrice }
        return "\(product.displayPrice) / \(periodDescription(period))"
    }

    private var freeTrialText: String? {
        guard hasFreeTrial, let offerPeriod = product?.subscription?.introductoryOffer?.period else {
            return nil
        }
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

                Text("Unlock Nodex")
                    .font(.title)
                    .fontWeight(.bold)
                    .onTapGesture { handleDevTap() }

                Text("Monitor your Linux servers, anywhere.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let recurringPriceText {
                    Text(recurringPriceText)
                        .font(.headline)
                        .foregroundStyle(.primary)
                } else if let loadError = subscriptionManager.loadError {
                    VStack(spacing: 12) {
                        Text("Unable to load subscription")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await subscriptionManager.loadProduct() }
                        } label: {
                            Text("Retry")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 32)
                                .padding(.vertical, 10)
                                .background(Color.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.8)
                        Text("Loading subscription...")
                            .font(.caption)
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
                PaywallFeature(text: "All future updates included")
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            // Trial badge + renewal info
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

            // Terms & Privacy — shown above subscribe button per App Store guidelines
            HStack(spacing: 16) {
                Link("Terms of Use (EULA)", destination: termsURL)
                Text("•").foregroundStyle(.secondary)
                Link("Privacy Policy", destination: privacyURL)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)

            // Subscribe button
            Button { subscribe() } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Text(hasFreeTrial ? "Start Free Trial" : "Subscribe Now")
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

            if let onDemoMode {
                Button("Enter Demo Mode") { onDemoMode() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Button("Restore Purchases") { restore() }
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if showingError, let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 24)
            }

            Spacer().frame(height: 8)
        }
        .background(Color(uiColor: .systemBackground))
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }

    // MARK: - Actions

    private func subscribe() {
        Task {
            do {
                try await subscriptionManager.purchase()
                if subscriptionManager.isSubscribed { onSubscribed() }
            } catch {
                if let e = error as? SubscriptionError, case .userCancelled = e { return }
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

    // MARK: - Helpers

    private func periodDescription(_ period: Product.SubscriptionPeriod) -> String {
        let value = period.value
        switch period.unit {
        case .day:   return value == 1 ? "day"   : "\(value) days"
        case .week:  return value == 1 ? "week"  : "\(value) weeks"
        case .month: return value == 1 ? "month" : "\(value) months"
        case .year:  return value == 1 ? "year"  : "\(value) years"
        @unknown default: return "\(value) periods"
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

// MARK: - Feature Row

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
