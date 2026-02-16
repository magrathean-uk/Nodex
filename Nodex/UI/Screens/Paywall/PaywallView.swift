import StoreKit
import SwiftUI

/// Subscription paywall screen
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let onSubscribed: () -> Void

    @State private var errorMessage: String?
    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif
    private var product: Product? { subscriptionManager.product }
    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            // Hero
            VStack(spacing: 14) {
                AppIconView(
                    size: 72,
                    cornerRadius: 16,
                    shadowRadius: 14,
                    shadowOffset: CGSize(width: 0, height: 6)
                )
                .onTapGesture { handleDevTap() }

                VStack(spacing: 4) {
                    Text("Nodex Premium")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .onTapGesture { handleDevTap() }

                    Text("Unlock every feature")
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
                }
            }

            Spacer(minLength: 20)

            // Features
            VStack(spacing: 0) {
                PaywallFeatureRow(icon: "chart.line.uptrend.xyaxis", text: "Unlimited server monitoring")
                payDivider
                PaywallFeatureRow(icon: "waveform.path.ecg", text: "Real-time metrics streaming")
                payDivider
                PaywallFeatureRow(icon: "gearshape.2.fill", text: "Systemd service management")
                payDivider
                PaywallFeatureRow(icon: "clock.arrow.circlepath", text: "Historical data & export")
                payDivider
                PaywallFeatureRow(icon: "bell.badge.fill", text: "Alert configuration")
                payDivider
                PaywallFeatureRow(icon: "arrow.down.circle.fill", text: "All future updates")
            }
            .liquidGlass(padding: 0)
            .padding(.horizontal, 24)

            Spacer(minLength: 20)

            // Pricing
            if let product {
                VStack(spacing: 10) {
                    if let offer = product.subscription?.introductoryOffer {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(DS.success)
                                .font(.caption)
                            Text(trialBadgeText(for: offer))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.success)
                        }
                    }

                    Text(priceLine(for: product))
                        .font(.system(.title3, design: .rounded, weight: .semibold))

                    if product.subscription?.introductoryOffer != nil {
                        Text("Cancel anytime during trial")
                            .font(.caption)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
                .frame(maxWidth: .infinity)
                .liquidGlass(padding: 18)
                .padding(.horizontal, 24)
            }

            Spacer(minLength: 16)

            // Subscribe button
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
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .background(DS.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .disabled(subscriptionManager.isLoading || product == nil)
            .padding(.horizontal, 24)

            // Restore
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
            .font(.subheadline.weight(.medium))
            .foregroundStyle(DS.textSecondary)
            .padding(.top, 12)

            // Legal
            HStack(spacing: 12) {
                if let termsURL {
                    Link("Terms", destination: termsURL)
                }
                Text("·")
                    .foregroundStyle(DS.textTertiary)
                if let privacyURL {
                    Link("Privacy", destination: privacyURL)
                }
            }
            .font(.caption)
            .foregroundStyle(DS.textTertiary)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .background {
            AppBackground()
        }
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

    private var payDivider: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 0.5)
            .padding(.leading, 52)
    }

    private var hasTrial: Bool {
        product?.subscription?.introductoryOffer != nil
    }

    private func trialBadgeText(for offer: Product.SubscriptionOffer) -> String {
        let period = offer.period
        switch period.unit {
        case .week:
            return "\(period.value * 7) days free"
        case .day:
            return "\(period.value) days free"
        default:
            let unit = period.unit.displayName(count: period.value)
            return "\(period.value) \(unit) free"
        }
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

private struct PaywallFeatureRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(DS.accent)
                .frame(width: 24, alignment: .center)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(DS.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
