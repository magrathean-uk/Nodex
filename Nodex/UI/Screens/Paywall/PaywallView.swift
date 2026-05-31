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

    private let termsURL = URL(string: "https://nodexapp.eu/terms/")!
    private let privacyURL = URL(string: "https://nodexapp.eu/privacy/")!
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
        VStack(spacing: isTight ? AppSpacing.s : AppSpacing.m) {
            pageContent(isTight: isTight, availableWidth: availableWidth)
            Spacer(minLength: isTight ? AppSpacing.s : AppSpacing.m)
            insetActionBar(isTight: isTight, availableWidth: availableWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, isTight ? AppSpacing.l : AppSpacing.xxl)
        .safeAreaPadding(.bottom, isTight ? AppSpacing.m : DS.screenPadding)
    }

    private func scrollingPage(isTight: Bool, availableWidth: CGFloat) -> some View {
        ScrollView(showsIndicators: false) {
            pageContent(isTight: isTight, availableWidth: availableWidth)
                .padding(.top, isTight ? AppSpacing.l : AppSpacing.xxl)
                .padding(.bottom, isTight ? AppSpacing.m : DS.sectionSpacing)
        }
        .safeAreaInset(edge: .bottom) {
            insetActionBar(isTight: isTight, availableWidth: availableWidth)
        }
    }

    private func pageContent(isTight: Bool, availableWidth: CGFloat) -> some View {
        let horizontalInset = isTight ? AppSpacing.l : DS.screenPadding
        let contentWidth = PaywallPresentationPolicy.contentColumnWidth(
            availableWidth: availableWidth,
            horizontalInset: horizontalInset,
            maxRegularWidth: sizeClass == .regular ? DS.contentMaxWidth : nil
        )
        let horizontalNudge = PaywallPresentationPolicy.compactHorizontalNudge(
            availableWidth: availableWidth,
            isRegularWidth: sizeClass == .regular
        )

        return VStack(spacing: isTight ? AppSpacing.s : AppSpacing.m) {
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
            VStack(spacing: isTight ? AppSpacing.s : AppSpacing.m) {
                AppIconView(
                    size: isTight ? 60 : 72,
                    cornerRadius: isTight ? AppCornerRadius.compactCard : AppCornerRadius.card,
                    shadowRadius: isTight ? 12 : 14,
                    shadowOffset: CGSize(width: 0, height: 8)
                )
                .onTapGesture { handleDevTap() }

                VStack(spacing: isTight ? AppSpacing.xs : AppSpacing.s) {
                    Text("Upgrade to Premium")
                        .font(isTight ? DS.titleFont : DS.largeTitleFont)
                        .tracking(AppTracking.tightTitle)
                        .multilineTextAlignment(.center)
                        .onTapGesture { handleDevTap() }

                    Text("Overview, network, and core diagnostics stay available. Premium unlocks control surfaces and export tools.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("7 day free trial for new users")
                    .font(DS.chipFont)
                    .foregroundStyle(DS.accentPrimary)
                    .padding(.horizontal, AppSpacing.m)
                    .padding(.vertical, AppSpacing.xs + 2)
                    .background(
                        DS.accentPrimary.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                            .strokeBorder(DS.accentPrimary.opacity(0.20), lineWidth: 0.75)
                    )
            }
            .padding(isTight ? AppSpacing.m : AppSpacing.l)
            .frame(width: contentWidth)
        }
    }

    private func featuresCard(isTight: Bool, contentWidth: CGFloat) -> some View {
        Card {
            VStack(alignment: .leading, spacing: isTight ? AppSpacing.s : AppSpacing.l) {
                Text("Premium unlocks")
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)

                VStack(alignment: .leading, spacing: isTight ? AppSpacing.s : AppSpacing.s + 2) {
                    PaywallFeature(icon: "shippingbox.fill", text: "Container start, stop, restart, and remove actions")
                    PaywallFeature(icon: "power.circle.fill", text: "Service start, stop, restart, enable, and disable")
                    PaywallFeature(icon: "square.and.arrow.up", text: "CSV export for captured history")
                    PaywallFeature(icon: "sparkles", text: "New premium tools as they ship")
                }
            }
            .padding(isTight ? AppSpacing.m : AppSpacing.l)
            .frame(width: contentWidth, alignment: .leading)
        }
    }

    private func actionBar(isTight: Bool, availableWidth: CGFloat) -> some View {
        Card {
            VStack(spacing: isTight ? AppSpacing.s : AppSpacing.s + 2) {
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
                    .font(DS.rowTitleFont)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaywallPrimaryButtonStyle())
                .disabled(subscriptionManager.isLoading || product == nil)

                if stacksSecondaryActions(for: availableWidth) {
                    VStack(spacing: isTight ? AppSpacing.s + 2 : DS.contentSpacing) {
                        restoreButton
                        manageButton
                    }
                } else {
                    HStack(spacing: isTight ? AppSpacing.s + 2 : DS.contentSpacing) {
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
                        HStack(spacing: AppSpacing.xs + 2) {
                            Image(systemName: "sparkles")
                                .font(DS.rowTitleFont)
                            Text("Try Demo")
                                .font(DS.rowTitleFont)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DSSecondaryButtonStyle())
                }

                if showingError, let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                        .multilineTextAlignment(.center)
                        .transition(.opacity)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppSpacing.s + 2) {
                        Link("Terms of Use", destination: termsURL)
                        Text("·")
                            .foregroundStyle(DS.textTertiary)
                        Link("Privacy Policy", destination: privacyURL)
                    }

                    VStack(spacing: AppSpacing.xs) {
                        Link("Terms of Use", destination: termsURL)
                        Link("Privacy Policy", destination: privacyURL)
                    }
                }
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
                .multilineTextAlignment(.center)
            }
            .padding(isTight ? AppSpacing.s + 2 : AppSpacing.m)
        }
    }

    private func insetActionBar(isTight: Bool, availableWidth: CGFloat) -> some View {
        let horizontalPadding = isTight ? AppSpacing.l : DS.screenPadding
        let compactGuardRail = sizeClass == .regular ? CGFloat(0) : AppSpacing.m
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
        .padding(.top, isTight ? AppSpacing.s : DS.sectionSpacing)
        .padding(.bottom, isTight ? 0 : AppSpacing.xs + 2)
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
        HStack(alignment: .top, spacing: AppSpacing.s + 2) {
            Image(systemName: icon)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.accentPrimary)
                .frame(width: 22)
            Text(verbatim: text)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PaywallPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, DS.cardPadding)
            .frame(height: AppLayout.buttonHeight)
            .background(
                LinearGradient(
                    colors: [Color.drivingBlue, Color.superchargingPurple.opacity(0.88)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: Color.drivingBlue.opacity(0.32), radius: 12, x: 0, y: 6)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }
}

private struct PaywallSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.rowSubtitleFont.weight(.semibold))
            .foregroundStyle(DS.textPrimary)
            .lineLimit(2)
            .minimumScaleFactor(0.82)
            .multilineTextAlignment(.center)
            .padding(.horizontal, AppSpacing.s + 2)
            .frame(maxWidth: .infinity)
            .frame(minHeight: AppLayout.buttonHeight - 4)
            .background(
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .fill(.thinMaterial)
            )
            .overlay {
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .strokeBorder(DS.strokeStrong, lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }
}
