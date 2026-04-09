import StoreKit
import SwiftUI

/// Subscription paywall screen
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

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

    private var trialThenPriceText: String? {
        guard let recurringPriceText else { return nil }
        guard let freeTrialText else { return recurringPriceText }
        return "\(freeTrialText), then \(recurringPriceText)"
    }

    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")!
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")!
    private let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                BackgroundGradient.animatedDefault

                ViewThatFits(in: .vertical) {
                    fixedPage(isTight: usesTightLayout(for: proxy.size.height))
                    scrollingPage(isTight: usesTightLayout(for: proxy.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func fixedPage(isTight: Bool) -> some View {
        VStack(spacing: isTight ? 10 : 12) {
            pageContent(isTight: isTight)
            Spacer(minLength: isTight ? 8 : 12)
            insetActionBar(isTight: isTight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, isTight ? 18 : 24)
        .safeAreaPadding(.bottom, isTight ? 12 : DS.screenPadding)
    }

    private func scrollingPage(isTight: Bool) -> some View {
        ScrollView(showsIndicators: false) {
            pageContent(isTight: isTight)
                .padding(.top, isTight ? 18 : 24)
                .padding(.bottom, isTight ? 12 : DS.sectionSpacing)
        }
        .safeAreaInset(edge: .bottom) {
            insetActionBar(isTight: isTight)
        }
    }

    private func pageContent(isTight: Bool) -> some View {
        VStack(spacing: isTight ? 10 : 12) {
            heroCard(isTight: isTight)
            subscriptionCard(isTight: isTight)
            featuresCard(isTight: isTight)
        }
        .padding(.horizontal, isTight ? 16 : DS.screenPadding)
        .frame(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func heroCard(isTight: Bool) -> some View {
        VStack(spacing: isTight ? 10 : 12) {
            AppIconView(
                size: isTight ? 60 : 72,
                cornerRadius: isTight ? 16 : 18,
                shadowRadius: isTight ? 12 : 14,
                shadowOffset: CGSize(width: 0, height: 8)
            )
            .onTapGesture { handleDevTap() }

            VStack(spacing: isTight ? 6 : 8) {
                Text("Unlock Nodex")
                    .font(isTight ? .title2.weight(.bold) : .title.weight(.bold))
                    .multilineTextAlignment(.center)
                    .onTapGesture { handleDevTap() }

                Text("Premium server monitoring, Docker control, alerts, and logs.")
                    .font(isTight ? .caption : .footnote)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let freeTrialText {
                Text(freeTrialText.uppercased())
                    .font(DS.chipFont)
                    .foregroundStyle(DS.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassPill(padding: 0)
            }
        }
        .frame(maxWidth: .infinity)
        .glassCard(padding: isTight ? 12 : 14)
    }

    private func subscriptionCard(isTight: Bool) -> some View {
        VStack(alignment: .leading, spacing: isTight ? 10 : DS.sectionSpacing) {
            Text("Subscription")
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            Group {
                if let trialThenPriceText {
                    Text(trialThenPriceText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(DS.textPrimary)
                } else if let recurringPriceText {
                    Text(recurringPriceText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(DS.textPrimary)
                } else if let loadError = subscriptionManager.loadError {
                    Text(loadError)
                        .font(.body)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    HStack(spacing: isTight ? 10 : DS.sectionSpacing) {
                        ProgressView()
                        Text("Loading App Store pricing…")
                            .font(.body)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
            }

            Text("Shown in your local App Store currency and billing region.")
                .font(isTight ? .caption : .footnote)
                .foregroundStyle(DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if subscriptionManager.loadError != nil {
                Button("Retry App Store Load") {
                    clearTransientError()
                    Task {
                        await subscriptionManager.loadProduct()
                        await subscriptionManager.refreshStatus()
                    }
                }
                .buttonStyle(PaywallSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(padding: isTight ? 14 : DS.cardPadding)
    }

    private func featuresCard(isTight: Bool) -> some View {
        VStack(alignment: .leading, spacing: isTight ? 10 : DS.sectionSpacing) {
            Text("Included")
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            VStack(alignment: .leading, spacing: isTight ? 8 : 10) {
                PaywallFeature(icon: "waveform.path.ecg", text: "Live CPU, memory, disk, and network")
                PaywallFeature(icon: "shippingbox.fill", text: "Docker containers and quick actions")
                PaywallFeature(icon: "power.circle.fill", text: "Service control and log access")
                PaywallFeature(icon: "sparkles", text: "Alerts and premium updates")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(padding: isTight ? 12 : 14)
    }

    private func actionBar(isTight: Bool) -> some View {
        VStack(spacing: isTight ? 8 : 10) {
            Button {
                subscribe()
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Text(hasFreeTrial ? "Start Free Trial" : "Subscribe")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PaywallPrimaryButtonStyle())
            .disabled(subscriptionManager.isLoading || product == nil)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: isTight ? 10 : DS.sectionSpacing) {
                    restoreButton
                    manageButton
                }

                VStack(spacing: isTight ? 10 : DS.sectionSpacing) {
                    restoreButton
                    manageButton
                }
            }

            if let onDemoMode {
                Button("Try Demo Instead") {
                    clearTransientError()
                    onDemoMode()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.textSecondary)
            }

            if showingError, let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(DS.destructive)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Link("Terms of Use", destination: termsURL)
                Text("·")
                    .foregroundStyle(DS.textSecondary)
                Link("Privacy Policy", destination: privacyURL)
            }
            .font(.caption2)
            .foregroundStyle(DS.textSecondary)
        }
        .glassCard(padding: isTight ? 10 : 12)
        .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
    }

    private func insetActionBar(isTight: Bool) -> some View {
        actionBar(isTight: isTight)
            .padding(.horizontal, isTight ? 16 : DS.screenPadding)
            .padding(.top, isTight ? 8 : DS.sectionSpacing)
            .padding(.bottom, isTight ? 0 : 6)
    }

    private var restoreButton: some View {
        Button("Restore Purchases") {
            restore()
        }
        .buttonStyle(PaywallSecondaryButtonStyle())
        .disabled(subscriptionManager.isLoading)
    }

    private var manageButton: some View {
        Button("Manage Subscription") {
            clearTransientError()
            openURL(manageSubscriptionsURL)
        }
        .buttonStyle(PaywallSecondaryButtonStyle())
    }

    // MARK: - Actions

    private func subscribe() {
        clearTransientError()
        Task {
            do {
                try await subscriptionManager.purchase()
                if subscriptionManager.isSubscribed {
                    onSubscribed()
                }
            } catch {
                if let e = error as? SubscriptionError, case .userCancelled = e { return }
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func restore() {
        clearTransientError()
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
        case .day: return value == 1 ? "day" : "\(value) days"
        case .week: return value == 1 ? "week" : "\(value) weeks"
        case .month: return value == 1 ? "month" : "\(value) months"
        case .year: return value == 1 ? "year" : "\(value) years"
        @unknown default: return "\(value) periods"
        }
    }

    private func clearTransientError() {
        showingError = false
        errorMessage = nil
    }

    private func usesTightLayout(for availableHeight: CGFloat) -> Bool {
        availableHeight < 860 || dynamicTypeSize >= .xxLarge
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

private struct PaywallFeature: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textPrimary)
                .frame(width: 20)
            Text(verbatim: text)
                .font(.subheadline)
                .foregroundStyle(DS.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PaywallPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, DS.cardPadding)
            .frame(height: 48)
            .background(
                LinearGradient(
                    colors: [Color.drivingBlue, Color.superchargingPurple.opacity(0.88)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: RoundedRectangle(cornerRadius: DS.cardRadiusSmall, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.92 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct PaywallSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DS.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: DS.cardRadiusSmall, style: .continuous)
                    .fill(.thinMaterial)
            )
            .overlay {
                RoundedRectangle(cornerRadius: DS.cardRadiusSmall, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
