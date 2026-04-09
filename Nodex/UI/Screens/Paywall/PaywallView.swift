import StoreKit
import SwiftUI

/// Subscription paywall screen
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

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

    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")

    var body: some View {
        ZStack {
            AppBackground()

            Circle()
                .fill(DS.accentSoft.opacity(0.22))
                .frame(width: 300, height: 300)
                .blur(radius: 42)
                .offset(x: 140, y: -190)

            Circle()
                .fill(DS.success.opacity(0.12))
                .frame(width: 220, height: 220)
                .blur(radius: 52)
                .offset(x: -150, y: 260)

            ScrollView {
                VStack(spacing: 24) {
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
                            .foregroundStyle(DS.textSecondary)

                        if let recurringPriceText {
                            Text(recurringPriceText)
                                .font(.headline)
                                .foregroundStyle(DS.textPrimary)
                        } else if let loadError = subscriptionManager.loadError {
                            VStack(spacing: 12) {
                                Text("Unable to load subscription")
                                    .font(.subheadline)
                                    .foregroundStyle(DS.destructive)
                                Text(loadError)
                                    .font(.caption)
                                    .foregroundStyle(DS.textSecondary)
                                Button {
                                    Task {
                                        await subscriptionManager.loadProduct()
                                        await subscriptionManager.refreshStatus()
                                    }
                                } label: {
                                    Text("Retry")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.textPrimary)
                                        .padding(.horizontal, 32)
                                        .padding(.vertical, 10)
                                        .background(DS.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.8)
                                Text("Loading subscription...")
                                    .font(.caption)
                                    .foregroundStyle(DS.textSecondary)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        PaywallFeature(text: "Unlimited server monitoring")
                        PaywallFeature(text: "Real-time metrics & streaming")
                        PaywallFeature(text: "Service management & controls")
                        PaywallFeature(text: "Alerts & log analysis")
                        PaywallFeature(text: "All future updates included")
                    }
                    .padding(.horizontal, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let freeTrialText, let recurringPriceText {
                        VStack(spacing: 8) {
                            Text(freeTrialText.uppercased())
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundStyle(DS.success)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(DS.success.opacity(0.16))
                                .clipShape(Capsule())

                            Text("Then \(recurringPriceText). Cancel anytime in Settings.")
                                .font(.caption)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(DS.surfaceSecondary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(DS.strokeSubtle, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    // Terms & Privacy — shown above subscribe button per App Store guidelines
                    HStack(spacing: 16) {
                        if let termsURL {
                            Link("Terms of Use (EULA)", destination: termsURL)
                        }
                        if termsURL != nil && privacyURL != nil {
                            Text("•").foregroundStyle(DS.textSecondary)
                        }
                        if let privacyURL {
                            Link("Privacy Policy", destination: privacyURL)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)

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
                                colors: [DS.accent, DS.success],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(subscriptionManager.isLoading || product == nil)

                    if let onDemoMode {
                        Button("Enter Demo Mode") { onDemoMode() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DS.textSecondary)
                    }

                    Button("Restore Purchases") { restore() }
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
                        .disabled(subscriptionManager.isLoading)

                    if showingError, let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(DS.destructive)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
            }
        }
        .task {
            await subscriptionManager.bootstrap()
        }
        .onChange(of: subscriptionManager.status) { _, _ in
            if subscriptionManager.isSubscribed {
                onSubscribed()
                dismiss()
            }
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
                .foregroundStyle(DS.success)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(DS.textPrimary)
        }
    }
}
