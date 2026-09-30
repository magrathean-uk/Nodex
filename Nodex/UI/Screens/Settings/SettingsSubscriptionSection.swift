import StoreKit
import SwiftUI

extension SettingsView {
    var premiumSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Premium")
            Card {
                VStack(spacing: 0) {
                    statusRows
                        .transition(.opacity.combined(with: .move(edge: .top)))

                    CardDivider()
                    CardRow(
                        title: "Core diagnostics",
                        subtitle: "Overview, network, service status, container reads, and settings stay available without Premium.",
                        leadingIcon: "checkmark.shield",
                        leadingIconColor: DS.textSecondary
                    )
                    if subscriptionManager.hasLegacySubscription {
                        CardDivider()
                        CardRow(
                            title: "Manage Existing Subscription",
                            leadingIcon: "rectangle.and.pencil.and.ellipsis",
                            leadingIconColor: DS.textSecondary,
                            action: {
                                if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                                    openURL(url)
                                }
                            }
                        )
                        .accessibilityIdentifier("settings.manageLegacySubscription")
                    }
                    CardDivider()
                    CardRow(
                        title: "Restore Purchases",
                        leadingIcon: "arrow.clockwise.circle.fill",
                        leadingIconColor: DS.textSecondary,
                        action: restorePurchases
                    )
                    .disabled(subscriptionManager.isLoading)
                    .accessibilityIdentifier("settings.restorePurchases")
                }
                .animation(DS.springSnappy, value: subscriptionManager.status)
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
        }
    }

    @ViewBuilder
    var statusRows: some View {
        switch subscriptionManager.status {
        case .active(let renewalDate):
            CardRow(
                title: "Status",
                value: renewalDate == nil ? "Premium unlocked" : "Existing subscription",
                leadingIcon: "checkmark.circle.fill",
                leadingIconColor: DS.success
            )
            if let date = renewalDate {
                CardDivider()
                CardRow(
                    title: "Current period ends",
                    value: date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)),
                    leadingIcon: "calendar",
                    leadingIconColor: DS.textSecondary
                )
                CardDivider()
                unlockRow
            }

        case .trial(let endDate):
            CardRow(
                title: "Status",
                value: "Full-access trial",
                leadingIcon: "sparkles",
                leadingIconColor: DS.accentPrimary
            )
            CardDivider()
            CardRow(
                title: "Trial ends",
                value: endDate.formatted(date: .abbreviated, time: .shortened),
                leadingIcon: "calendar",
                leadingIconColor: DS.textSecondary
            )
            CardDivider()
            CardRow(
                title: "Trial access",
                subtitle: subscriptionManager.hasLegacySubscription
                    ? "Every app feature is available. Review renewal details in Manage Existing Subscription."
                    : "Every app feature is available until the trial ends. No automatic charge.",
                leadingIcon: "checkmark.shield",
                leadingIconColor: DS.textSecondary
            )
            CardDivider()
            unlockRow

        case .inactive:
            if let displayPrice = subscriptionManager.product?.displayPrice {
                CardRow(
                    title: "Premium unlock",
                    subtitle: "One-time purchase. No subscription or automatic renewal.",
                    value: displayPrice,
                    leadingIcon: "creditcard",
                    leadingIconColor: DS.accentPrimary
                )
            } else {
                CardRow(
                    title: "Status",
                    value: "Core diagnostics",
                    leadingIcon: "creditcard",
                    leadingIconColor: DS.textSecondary
                )
            }
            if subscriptionManager.hasUsedTrial {
                CardDivider()
                CardRow(
                    title: "7-day trial",
                    value: "Ended",
                    leadingIcon: "calendar",
                    leadingIconColor: DS.textSecondary
                )
            }
            CardDivider()
            unlockRow

        case .unknown:
            CardRow(
                title: "Status",
                value: "Loading…",
                leadingIcon: "hourglass",
                leadingIconColor: DS.textSecondary
            )
            CardDivider()
            unlockRow
        }
    }

    var unlockRow: some View {
        CardRow(
            title: "Unlock Premium",
            subtitle: subscriptionManager.canStartTrial ? "Try every feature free for 7 days, or unlock once." : nil,
            leadingIcon: "arrow.up.right.circle.fill",
            leadingIconColor: DS.accentPrimary,
            action: { showPaywall = true }
        )
        .accessibilityIdentifier("settings.unlockPremium")
    }

    func restorePurchases() {
        Task {
            do {
                try await subscriptionManager.restore()
                if !subscriptionManager.isSubscribed {
                    purchaseErrorMessage = "No Premium unlock or active trial was found."
                    showPurchaseError = true
                }
            } catch {
                purchaseErrorMessage = error.localizedDescription
                showPurchaseError = true
            }
        }
    }
}
