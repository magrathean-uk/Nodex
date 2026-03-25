import StoreKit
import SwiftUI

// MARK: - Subscription Step

struct SubscriptionStep: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    #if DEV_UNLOCK
        @AppStorage(BuildGate.devUnlockKey) private var devUnlock = false
    #endif
    @State private var showError = false
    @State private var errorMessage = ""

    let animationTrigger: Int
    let onContinue: () -> Void
    private var product: Product? { subscriptionManager.product }

    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)

                    // Header
                    VStack(spacing: 12) {
                        ViewThatFits(in: .vertical) {
                            heroIcon(size: 80)
                            heroIcon(size: 68)
                            heroIcon(size: 56)
                        }
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                        VStack(spacing: 6) {
                            Text("Start Your Free Trial")
                                .font(.system(.title2, design: .rounded, weight: .bold))

                            Text("Full access to every feature.")
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .staggeredReveal(index: 1, trigger: animationTrigger)
                    }

                    Spacer(minLength: 24)

                    // Pricing card
                    if let product {
                        VStack(spacing: 14) {
                            // Trial badge
                            if let offer = product.subscription?.introductoryOffer {
                                Text(trialText(for: product))
                                    .font(.system(.title3, design: .rounded, weight: .bold))

                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(DS.success)
                                        .font(.caption)
                                    Text(trialBadgeText(for: offer))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DS.success)
                                }
                            }

                            Text(priceText(for: product))
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)

                            Text("Cancel anytime · No commitment")
                                .font(.caption)
                                .foregroundStyle(DS.textTertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .liquidGlass(padding: 20)
                        .staggeredReveal(index: 2, trigger: animationTrigger)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.9)
                            Text("Loading…")
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .liquidGlass(padding: 20)
                        .staggeredReveal(index: 2, trigger: animationTrigger)
                    }

                    if showError {
                        OnboardingInlineNotice(text: errorMessage, kind: .error, isVerbatim: true)
                            .padding(.top, 12)
                    }

                    Spacer(minLength: 16)

                    Button("Restore purchase") { restorePurchase() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DS.accent)
                        .frame(maxWidth: .infinity)
                        .staggeredReveal(index: 3, trigger: animationTrigger)

                    Spacer(minLength: 8)
                }
                .padding(.horizontal, DS.screenPadding)
            },
            bottomBar: {
                OnboardingBottomBar(
                    primaryTitle: primaryTitle,
                    primaryDisabled: subscriptionManager.isLoading,
                    isLoading: subscriptionManager.isLoading,
                    onPrimary: {
                        if canContinueWithoutPurchase {
                            onContinue()
                        } else {
                            startTrial()
                        }
                    }
                )
            }
        )
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        AppIconView(
            size: size,
            cornerRadius: size * 0.22,
            shadowRadius: 14,
            shadowOffset: CGSize(width: 0, height: 10)
        )
    }

    private var canContinueWithoutPurchase: Bool {
        if subscriptionManager.isSubscribed { return true }
        #if NO_PAYWALL
            return true
        #elseif DEV_UNLOCK
            return devUnlock
        #else
            return false
        #endif
    }

    private var primaryTitle: String {
        if canContinueWithoutPurchase { return "Continue" }
        return hasTrial ? "Start free trial" : "Subscribe"
    }

    private var hasTrial: Bool {
        guard let product else { return true }
        return product.subscription?.introductoryOffer != nil
    }

    private func trialText(for product: Product) -> String {
        guard let offer = product.subscription?.introductoryOffer else {
            return "Subscription required"
        }
        let period = offer.period
        switch period.unit {
        case .week:
            return "\(period.value * 7)-day free trial"
        case .day:
            return "\(period.value)-day free trial"
        default:
            let unit = period.unit.displayName(count: period.value)
            return "Free for \(period.value) \(unit)"
        }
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

    private func priceText(for product: Product) -> String {
        guard let period = product.subscription?.subscriptionPeriod else {
            return "Then \(product.displayPrice)/year"
        }
        let unit = period.unit.displayName(count: period.value)
        if period.unit == .year && period.value == 1 {
            return "Then \(product.displayPrice)/year"
        }
        return "Then \(product.displayPrice)/\(unit)"
    }

    private func startTrial() {
        Task {
            do {
                try await subscriptionManager.purchase()
                onContinue()
            } catch {
                if case SubscriptionError.userCancelled = error {
                    return
                }
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    private func restorePurchase() {
        Task {
            do {
                try await subscriptionManager.restore()
                if subscriptionManager.isSubscribed {
                    onContinue()
                } else {
                    errorMessage = "No active subscription found"
                    showError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }
}
