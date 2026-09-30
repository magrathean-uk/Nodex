import NodexCore
import StoreKit
import SwiftUI

/// Optional full-access trial and one-time unlock.
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    let onSubscribed: () -> Void
    var isAccessGatePresentation = false
    var onDemoMode: (() -> Void)? = nil

    @State private var errorMessage: String?
    @State private var showingError = false
    @State private var isRetryingProducts = false
    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif

    private let termsURL = URL(string: "https://nodexapp.eu/terms/")!
    private let privacyURL = URL(string: "https://nodexapp.eu/privacy/")!
    private let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    private var product: Product? { subscriptionManager.product }
    private var offersTrial: Bool {
        subscriptionManager.canStartTrial && subscriptionManager.trialProduct != nil && product != nil
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NodexPaywallDesign.Spacing.m) {
                    heroCopy
                    capabilitiesCard
                    trialDetails
                    if showsDemoAction, let onDemoMode {
                        Button("Enter Demo Mode") {
                            clearTransientError()
                            onDemoMode()
                        }
                        .font(NodexPaywallDesign.Typography.action)
                        .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                    }
                }
                .frame(maxWidth: NodexPaywallDesign.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, NodexPaywallDesign.Spacing.m)
                .padding(.top, NodexPaywallDesign.Spacing.s)
                .padding(.bottom, NodexPaywallDesign.Spacing.m)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("paywall.content")
            .safeAreaInset(edge: .top, spacing: 0) {
                premiumHeader
                    .padding(.horizontal, NodexPaywallDesign.Spacing.m)
                    .padding(.vertical, NodexPaywallDesign.Spacing.s)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar
                    .frame(maxWidth: NodexPaywallDesign.contentMaxWidth)
                    .padding(.horizontal, NodexPaywallDesign.Spacing.m)
                    .padding(.vertical, NodexPaywallDesign.Spacing.s)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .task {
            await subscriptionManager.bootstrap()
        }
        .onChange(of: subscriptionManager.status) { _, _ in
            if isAccessGatePresentation && subscriptionManager.isSubscribed { completeUnlock() }
        }
    }

    private var premiumHeader: some View {
        HStack(spacing: NodexPaywallDesign.Spacing.m) {
            AppIconView(size: 54, cornerRadius: NodexPaywallDesign.Radius.card)
                .onTapGesture { handleDevTap() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Nodex")
                    .font(NodexPaywallDesign.Typography.display)
                    .onTapGesture { handleDevTap() }
                    .accessibilityIdentifier("paywall.brand")
                Text("Full Access")
                    .font(NodexPaywallDesign.Typography.body)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: NodexPaywallDesign.Spacing.s)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(NodexPaywallDesign.Typography.action)
                    .foregroundStyle(.secondary)
                    .frame(width: NodexPaywallDesign.Control.minTapSize, height: NodexPaywallDesign.Control.minTapSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("paywall.close")
        }
        .frame(maxWidth: NodexPaywallDesign.contentMaxWidth)
    }

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: NodexPaywallDesign.Spacing.s) {
            Text("Unlock Full Access")
                .font(.title2.weight(.semibold))
                .accessibilityIdentifier("paywall.title")
            Text("Every feature. One purchase. Yours forever.")
                .font(NodexPaywallDesign.Typography.body)
                .foregroundStyle(.secondary)
            Text("Control containers and services with Full Access.")
                .font(NodexPaywallDesign.Typography.helper)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("paywall.featureReason")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: NodexPaywallDesign.Spacing.s) {
            PaywallFeature(systemImage: "server.rack", tint: .blue,
                           text: "Live system diagnostics")
            PaywallFeature(systemImage: "network", tint: .cyan,
                           text: "Network monitoring")
            PaywallFeature(systemImage: "shippingbox.fill", tint: .green,
                           text: "Container controls")
            PaywallFeature(systemImage: "power.circle.fill", tint: .orange,
                           text: "Service controls")
            PaywallFeature(systemImage: "chart.xyaxis.line", tint: .purple,
                           text: "History and CSV export")
            PaywallFeature(systemImage: "lock.shield.fill", tint: .blue,
                           text: "Secure SSH connections")
            PaywallFeature(systemImage: "sparkles", tint: .purple,
                           text: "Every app feature and future updates")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(NodexPaywallDesign.Spacing.m)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: NodexPaywallDesign.Radius.card, style: .continuous))
    }

    @ViewBuilder
    private var trialDetails: some View {
        if case .trial(let endDate) = subscriptionManager.status {
            Label(subscriptionManager.hasLegacySubscription
                  ? "Legacy subscription trial ends \(endDate.formatted(date: .abbreviated, time: .shortened))."
                  : "Full-access trial ends \(endDate.formatted(date: .abbreviated, time: .shortened)).",
                  systemImage: "clock")
                .font(NodexPaywallDesign.Typography.body)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("paywall.trialStatus")
        } else if subscriptionManager.isSubscribed {
            Label("Full Access is active", systemImage: "checkmark.seal.fill")
                .font(NodexPaywallDesign.Typography.body)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("paywall.trialStatus")
        } else if subscriptionManager.hasUsedTrial {
            Text("Your 7-day trial has ended")
                .font(NodexPaywallDesign.Typography.body)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("paywall.trialStatus")
            Text("Core diagnostics remain free. Container and service controls, and CSV export require Full Access.")
                .font(NodexPaywallDesign.Typography.helper)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if offersTrial {
            VStack(alignment: .leading, spacing: NodexPaywallDesign.Spacing.xs) {
                Text("Try the entire app free for 7 days")
                    .font(NodexPaywallDesign.Typography.rowTitle)
                    .accessibilityIdentifier("paywall.trialDisclosure")
                Text("The trial ends automatically. Core diagnostics remain free. Container and service controls, and CSV export require Full Access. Your saved data stays on your device.")
                    .font(NodexPaywallDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("paywall.afterTrialDisclosure")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let trialError = subscriptionManager.trialLoadError, !subscriptionManager.hasUsedTrial, !subscriptionManager.isSubscribed {
            Text(verbatim: trialError)
                .font(NodexPaywallDesign.Typography.helper)
                .foregroundStyle(.red)
            Button("Retry Trial") { retryProducts() }
                .font(NodexPaywallDesign.Typography.action)
                .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                .disabled(isBusy)
                .accessibilityIdentifier("paywall.retryTrial")
        }
    }

    private var actionBar: some View {
        VStack(spacing: NodexPaywallDesign.Spacing.xs) {
            priceStrip
            Button {
                unlock()
            } label: {
                Group {
                    if isBusy {
                        ProgressView().tint(.white)
                    } else {
                        Text("Unlock Full Access")
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: NodexPaywallDesign.Control.fullButtonMinHeight)
            }
            .buttonStyle(PaywallPrimaryButtonStyle())
            .disabled(isBusy || product == nil)
            .accessibilityIdentifier("paywall.unlock")
            if offersTrial {
                Button {
                    startTrial()
                } label: {
                    Text("Start 7-day Free Trial")
                }
                .buttonStyle(PaywallSecondaryButtonStyle())
                .disabled(isBusy)
                .accessibilityIdentifier("paywall.startTrial")
            }
            Text(subscriptionManager.hasLegacySubscription
                 ? "Review renewal details in Manage Existing Subscription."
                 : "The free trial never charges you automatically.")
                .font(NodexPaywallDesign.Typography.helper)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.trialChargeDisclosure")
            if showingError, let errorMessage {
                Text(verbatim: errorMessage)
                    .font(NodexPaywallDesign.Typography.helper)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("paywall.purchaseError")
            }
            legalAndRestoreRow
        }
    }

    @ViewBuilder
    private var priceStrip: some View {
        if let product {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: NodexPaywallDesign.Spacing.m) {
                    purchasePromise.fixedSize()
                    Spacer(minLength: NodexPaywallDesign.Spacing.xs)
                    priceLabel(product.displayPrice)
                }
                VStack(alignment: .leading, spacing: NodexPaywallDesign.Spacing.xs) {
                    purchasePromise
                    priceLabel(product.displayPrice)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(NodexPaywallDesign.Spacing.m)
            .background(NodexPaywallDesign.Brand.accent.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: NodexPaywallDesign.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: NodexPaywallDesign.Radius.card, style: .continuous)
                    .strokeBorder(NodexPaywallDesign.Brand.accent.opacity(0.25), lineWidth: 1)
            }
        } else if let loadError = subscriptionManager.loadError, !isRetryingProducts {
            Text(verbatim: loadError)
                .font(NodexPaywallDesign.Typography.body)
                .accessibilityIdentifier("paywall.productError")
            Button("Try Again") { retryProducts() }
                .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                .disabled(isBusy)
                .accessibilityIdentifier("paywall.retry")
        } else {
            ProgressView("Loading purchases")
                .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                .accessibilityIdentifier("paywall.loadingPrice")
        }
    }

    private var purchasePromise: some View {
        Text("One payment. No subscription.")
            .font(NodexPaywallDesign.Typography.rowTitle)
            .accessibilityIdentifier("paywall.purchaseTerms")
    }

    private func priceLabel(_ price: String) -> some View {
        Text(price)
            .font(NodexPaywallDesign.Typography.display)
            .foregroundStyle(NodexPaywallDesign.Brand.accent)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("paywall.price")
    }

    private var legalAndRestoreRow: some View {
        VStack(spacing: 0) {
            Button("Restore Purchases") {
                restore()
            }
            .font(NodexPaywallDesign.Typography.action)
            .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityIdentifier("paywall.restore")
            if subscriptionManager.hasLegacySubscription {
                Button("Manage Existing Subscription") {
                    clearTransientError()
                    openURL(manageSubscriptionsURL)
                }
                .font(NodexPaywallDesign.Typography.action)
                .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                .buttonStyle(.plain)
            }
            HStack(spacing: NodexPaywallDesign.Spacing.m) {
                Link("Terms of Use (EULA)", destination: termsURL)
                    .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
                Text("·").foregroundStyle(.tertiary)
                Link("Privacy Policy", destination: privacyURL)
                    .frame(minHeight: NodexPaywallDesign.Control.minTapSize)
            }
            .font(NodexPaywallDesign.Typography.caption)
        }
        .foregroundStyle(NodexPaywallDesign.Brand.accent)
    }

    // MARK: - Actions

    private func unlock() {
        clearTransientError()
        Task {
            do {
                try await subscriptionManager.purchase()
                if subscriptionManager.isSubscribed {
                    completeUnlock()
                }
            } catch {
                if let e = error as? SubscriptionError, case .userCancelled = e { return }
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func startTrial() {
        clearTransientError()
        Task {
            do {
                try await subscriptionManager.startTrial()
                if subscriptionManager.isSubscribed { completeUnlock() }
            } catch {
                if let error = error as? SubscriptionError, case .userCancelled = error { return }
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func retryProducts() {
        clearTransientError()
        isRetryingProducts = true
        Task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.loadTrialProduct()
            isRetryingProducts = false
        }
    }

    private func restore() {
        clearTransientError()
        Task {
            do {
                try await subscriptionManager.restore()
                if subscriptionManager.isSubscribed {
                    completeUnlock()
                } else {
                    errorMessage = "No Premium unlock or active trial was found."
                    showingError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    // MARK: - Helpers

    private var isBusy: Bool { subscriptionManager.isLoading || isRetryingProducts }

    private var showsDemoAction: Bool {
        NodexCore.PaywallPresentationPolicy.showsDemoAction(
            hasDemoHandler: onDemoMode != nil,
            isAccessGate: isAccessGatePresentation
        )
    }

    private func clearTransientError() {
        showingError = false
        errorMessage = nil
    }

    private func completeUnlock() {
        onSubscribed()
        dismiss()
    }

    private func handleDevTap() {
        #if DEV_UNLOCK
            devTapCount += 1
            if devTapCount >= 5 {
                UserDefaults.standard.set(true, forKey: BuildGate.devUnlockKey)
                Task {
                    await subscriptionManager.refreshStatus()
                    if subscriptionManager.isSubscribed { completeUnlock() }
                }
            }
        #endif
    }
}

private struct PaywallFeature: View {
    let systemImage: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(spacing: NodexPaywallDesign.Spacing.s) {
            Image(systemName: systemImage)
                .font(.system(size: NodexPaywallDesign.Icon.feature, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(NodexPaywallDesign.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PaywallPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(NodexPaywallDesign.Typography.action)
            .frame(maxWidth: .infinity)
            .frame(minHeight: NodexPaywallDesign.Control.fullButtonMinHeight)
            .padding(.horizontal, NodexPaywallDesign.Spacing.m)
            .foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: NodexPaywallDesign.Radius.control, style: .continuous)
                    .fill(NodexPaywallDesign.Brand.gradient)
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: NodexPaywallDesign.Radius.control))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.92 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(NodexPaywallDesign.Motion.quick, value: configuration.isPressed)
    }
}

private struct PaywallSecondaryButtonStyle: ButtonStyle {
    var isEmphasized: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(NodexPaywallDesign.Typography.action)
            .frame(maxWidth: .infinity)
            .frame(minHeight: NodexPaywallDesign.Control.fullButtonMinHeight)
            .padding(.horizontal, NodexPaywallDesign.Spacing.m)
            .foregroundStyle(isEmphasized ? Color.green : .primary)
            .glassEffect(.regular.tint(Color(.secondarySystemBackground)).interactive(true), in: .rect(cornerRadius: NodexPaywallDesign.Radius.control))
            .overlay {
                RoundedRectangle(cornerRadius: NodexPaywallDesign.Radius.control, style: .continuous)
                    .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(NodexPaywallDesign.Motion.quick, value: configuration.isPressed)
    }
}

// Exact paywall geometry and typography shared with the Termex reference.
private enum NodexPaywallDesign {
    enum Typography {
        static let display: Font = .title3.weight(.semibold)
        static let body: Font = .subheadline
        static let caption: Font = .caption
        static let rowTitle: Font = body.weight(.semibold)
        static let helper: Font = caption
        static let action: Font = body.weight(.semibold)
    }
    enum Icon { static let feature: CGFloat = 18 }
    enum Control {
        static let minTapSize: CGFloat = 44
        static let fullButtonMinHeight: CGFloat = 44
    }
    enum Spacing {
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
    }
    enum Radius {
        static let card: CGFloat = 10
        static let control: CGFloat = 8
    }
    enum Brand {
        static let accent = Color.accentColor
        static let violet = Color(red: 0.46, green: 0.40, blue: 0.96)
        static var gradient: LinearGradient {
            LinearGradient(colors: [accent, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
    enum Motion { static let quick: Animation = .spring(response: 0.22, dampingFraction: 0.78) }
    static let contentMaxWidth: CGFloat = 560
}
