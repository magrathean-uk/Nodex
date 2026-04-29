import NodexCore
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
    var isAccessGatePresentation = false
    var onDemoMode: (() -> Void)? = nil

    @State private var errorMessage: String?
    @State private var showingError = false
    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif

    private var product: Product? { subscriptionManager.product }

    private let termsURL = URL(string: "https://magrathean.uk/apps/nodex/terms")!
    private let privacyURL = URL(string: "https://magrathean.uk/apps/nodex/privacy")!
    private let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                BackgroundGradient.animatedDefault

                if prefersScrollableLayout(for: proxy.size.height) {
                    scrollingPage(
                        isTight: usesTightLayout(for: proxy.size.height),
                        availableWidth: proxy.size.width
                    )
                } else {
                    fixedPage(
                        isTight: usesTightLayout(for: proxy.size.height),
                        availableWidth: proxy.size.width
                    )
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

    private func fixedPage(isTight: Bool, availableWidth: CGFloat) -> some View {
        VStack(spacing: isTight ? 10 : 12) {
            pageContent(isTight: isTight, availableWidth: availableWidth)
            Spacer(minLength: isTight ? 8 : 12)
            insetActionBar(isTight: isTight, availableWidth: availableWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, isTight ? 18 : 24)
        .safeAreaPadding(.bottom, isTight ? 12 : DS.screenPadding)
    }

    private func scrollingPage(isTight: Bool, availableWidth: CGFloat) -> some View {
        ScrollView(showsIndicators: false) {
            pageContent(isTight: isTight, availableWidth: availableWidth)
                .padding(.top, isTight ? 18 : 24)
                .padding(.bottom, isTight ? 12 : DS.sectionSpacing)
        }
        .safeAreaInset(edge: .bottom) {
            insetActionBar(isTight: isTight, availableWidth: availableWidth)
        }
    }

    private func pageContent(isTight: Bool, availableWidth: CGFloat) -> some View {
        let horizontalInset = isTight ? CGFloat(16) : DS.screenPadding
        let contentWidth = PaywallPresentationPolicy.contentColumnWidth(
            availableWidth: availableWidth,
            horizontalInset: horizontalInset,
            maxRegularWidth: sizeClass == .regular ? DS.contentMaxWidth : nil
        )
        let horizontalNudge = PaywallPresentationPolicy.compactHorizontalNudge(
            availableWidth: availableWidth,
            isRegularWidth: sizeClass == .regular
        )

        return VStack(spacing: isTight ? 10 : 12) {
            centered {
                heroCard(isTight: isTight, contentWidth: contentWidth)
            }
            centered {
                featuresCard(isTight: isTight, contentWidth: contentWidth)
            }
        }
        .offset(x: horizontalNudge)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func heroCard(isTight: Bool, contentWidth: CGFloat) -> some View {
        Card {
            VStack(spacing: isTight ? 10 : 12) {
                AppIconView(
                    size: isTight ? 60 : 72,
                    cornerRadius: isTight ? 16 : 18,
                    shadowRadius: isTight ? 12 : 14,
                    shadowOffset: CGSize(width: 0, height: 8)
                )
                .onTapGesture { handleDevTap() }

                VStack(spacing: isTight ? 6 : 8) {
                    Text("Upgrade to Premium")
                        .font(isTight ? .title2.weight(.bold) : .title.weight(.bold))
                        .multilineTextAlignment(.center)
                        .onTapGesture { handleDevTap() }

                    Text("Overview, network, and core diagnostics stay available. Premium unlocks control surfaces and export tools.")
                        .font(isTight ? .caption : .footnote)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("7 day free trial for new users")
                    .font(DS.chipFont)
                    .foregroundStyle(DS.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassPill(padding: 0)
            }
            .padding(isTight ? 12 : 14)
            .frame(width: contentWidth)
        }
    }

    private func featuresCard(isTight: Bool, contentWidth: CGFloat) -> some View {
        Card {
            VStack(alignment: .leading, spacing: isTight ? 10 : DS.sectionSpacing) {
                Text("Premium unlocks")
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)

                VStack(alignment: .leading, spacing: isTight ? 8 : 10) {
                    PaywallFeature(icon: "shippingbox.fill", text: "Docker and Podman workspace with container actions")
                    PaywallFeature(icon: "power.circle.fill", text: "Service start, stop, restart, enable, and disable")
                    PaywallFeature(icon: "square.and.arrow.up", text: "CSV export for captured history")
                    PaywallFeature(icon: "sparkles", text: "New premium tools as they ship")
                }
            }
            .padding(isTight ? 12 : 14)
            .frame(width: contentWidth, alignment: .leading)
        }
    }

    private func actionBar(isTight: Bool, availableWidth: CGFloat) -> some View {
        Card {
            VStack(spacing: isTight ? 8 : 10) {
                Button {
                    subscribe()
                } label: {
                    Group {
                        if subscriptionManager.isLoading {
                            ProgressView().tint(.white)
                        } else {
                            Text("Subscribe")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaywallPrimaryButtonStyle())
                .disabled(subscriptionManager.isLoading || product == nil)

                if stacksSecondaryActions(for: availableWidth) {
                    VStack(spacing: isTight ? 10 : DS.sectionSpacing) {
                        restoreButton
                        manageButton
                    }
                } else {
                    HStack(spacing: isTight ? 10 : DS.sectionSpacing) {
                        restoreButton
                        manageButton
                    }
                }

                if showsDemoAction, let onDemoMode {
                    Divider()
                        .opacity(0.4)
                    Button {
                        clearTransientError()
                        onDemoMode()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.subheadline)
                            Text("Try Demo")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DSSecondaryButtonStyle())
                }

                if showingError, let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.footnote)
                        .foregroundStyle(DS.destructive)
                        .multilineTextAlignment(.center)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Link("Terms of Use", destination: termsURL)
                        Text("·")
                            .foregroundStyle(DS.textSecondary)
                        Link("Privacy Policy", destination: privacyURL)
                    }

                    VStack(spacing: 4) {
                        Link("Terms of Use", destination: termsURL)
                        Link("Privacy Policy", destination: privacyURL)
                    }
                }
                .font(.caption2)
                .foregroundStyle(DS.textSecondary)
                .multilineTextAlignment(.center)
            }
            .padding(isTight ? 10 : 12)
        }
    }

    private func insetActionBar(isTight: Bool, availableWidth: CGFloat) -> some View {
        let horizontalPadding = isTight ? CGFloat(16) : DS.screenPadding
        let compactGuardRail = sizeClass == .regular ? CGFloat(0) : CGFloat(12)
        let targetWidth = min(
            sizeClass == .regular ? DS.contentMaxWidth : .greatestFiniteMagnitude,
            max(0, availableWidth - (horizontalPadding * 2) - compactGuardRail)
        )
        let horizontalNudge = PaywallPresentationPolicy.compactHorizontalNudge(
            availableWidth: availableWidth,
            isRegularWidth: sizeClass == .regular
        )

        return centered {
            actionBar(isTight: isTight, availableWidth: availableWidth)
                .frame(width: targetWidth)
        }
        .offset(x: horizontalNudge)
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

    private func clearTransientError() {
        showingError = false
        errorMessage = nil
    }

    private func usesTightLayout(for availableHeight: CGFloat) -> Bool {
        PaywallPresentationPolicy.usesTightSpacing(
            availableHeight: availableHeight,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    private func prefersScrollableLayout(for availableHeight: CGFloat) -> Bool {
        PaywallPresentationPolicy.prefersScrollableLayout(
            availableHeight: availableHeight,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    private var showsDemoAction: Bool {
        PaywallPresentationPolicy.showsDemoAction(
            hasDemoHandler: onDemoMode != nil,
            isAccessGate: isAccessGatePresentation
        )
    }

    private func stacksSecondaryActions(for availableWidth: CGFloat) -> Bool {
        PaywallPresentationPolicy.stacksSecondaryActions(
            availableWidth: availableWidth,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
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

    private func centered<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}

private enum PaywallPresentationPolicy {
    static func prefersScrollableLayout(
        availableHeight: CGFloat,
        isAccessibilitySize: Bool
    ) -> Bool {
        NodexCore.PaywallPresentationPolicy.prefersScrollableLayout(
            availableHeight: Double(availableHeight),
            isAccessibilitySize: isAccessibilitySize
        )
    }

    static func usesTightSpacing(
        availableHeight: CGFloat,
        isAccessibilitySize: Bool
    ) -> Bool {
        NodexCore.PaywallPresentationPolicy.usesTightSpacing(
            availableHeight: Double(availableHeight),
            isAccessibilitySize: isAccessibilitySize
        )
    }

    static func showsDemoAction(
        hasDemoHandler: Bool,
        isAccessGate: Bool
    ) -> Bool {
        NodexCore.PaywallPresentationPolicy.showsDemoAction(
            hasDemoHandler: hasDemoHandler,
            isAccessGate: isAccessGate
        )
    }

    static func stacksSecondaryActions(
        availableWidth: CGFloat,
        isAccessibilitySize: Bool
    ) -> Bool {
        NodexCore.PaywallPresentationPolicy.stacksSecondaryActions(
            availableWidth: Double(availableWidth),
            isAccessibilitySize: isAccessibilitySize
        )
    }

    static func contentColumnWidth(
        availableWidth: CGFloat,
        horizontalInset: CGFloat,
        maxRegularWidth: CGFloat?
    ) -> CGFloat {
        CGFloat(
            NodexCore.PaywallPresentationPolicy.contentColumnWidth(
                availableWidth: Double(availableWidth),
                horizontalInset: Double(horizontalInset),
                maxRegularWidth: maxRegularWidth.map(Double.init)
            )
        )
    }

    static func compactHorizontalNudge(
        availableWidth: CGFloat,
        isRegularWidth: Bool
    ) -> CGFloat {
        CGFloat(
            NodexCore.PaywallPresentationPolicy.compactHorizontalNudge(
                availableWidth: Double(availableWidth),
                isRegularWidth: isRegularWidth
            )
        )
    }
}

struct PaywallFeature: View {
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
            .lineLimit(2)
            .minimumScaleFactor(0.82)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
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
