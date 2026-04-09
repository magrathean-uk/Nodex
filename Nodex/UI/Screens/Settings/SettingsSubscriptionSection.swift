import StoreKit
import SwiftUI

extension SettingsView {
    var subscriptionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Subscription",
                subtitle: "Localized StoreKit pricing and account recovery.",
                icon: "creditcard"
            )
            Card {
                switch subscriptionManager.status {
                case .active(let renewalDate):
                    CardRow(
                        title: "Status",
                        subtitle: "Premium access is live.",
                        value: "Active",
                        leadingIcon: "checkmark.circle.fill",
                        leadingIconColor: DS.success
                    )
                    if let date = renewalDate {
                        CardDivider()
                        CardRow(
                            title: "Renews On",
                            value: date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)),
                            leadingIcon: "calendar",
                            leadingIconColor: DS.textSecondary
                        )
                    }

                case .trial(let endDate):
                    CardRow(
                        title: "Status",
                        subtitle: "Trial access is active.",
                        value: "Trial",
                        leadingIcon: "sparkles",
                        leadingIconColor: DS.textSecondary
                    )
                    CardDivider()
                    CardRow(
                        title: "Ends On",
                        value: endDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)),
                        leadingIcon: "calendar",
                        leadingIconColor: DS.textSecondary
                    )

                case .inactive:
                    CardRow(
                        title: "Status",
                        subtitle: {
                            if let displayPrice = subscriptionManager.product?.displayPrice {
                                return "Shown for your storefront: \(displayPrice)."
                            }
                            return "Loading your App Store price."
                        }(),
                        value: "Inactive",
                        leadingIcon: "creditcard",
                        leadingIconColor: DS.warning
                    )
                    CardDivider()
                    CardRow(
                        title: "Subscribe to Nodex",
                        subtitle: "Open the premium paywall.",
                        leadingIcon: "arrow.up.right.circle.fill",
                        leadingIconColor: DS.textSecondary,
                        action: { showPaywall = true }
                    )

                case .unknown:
                    CardRow(
                        title: "Status",
                        subtitle: "Checking StoreKit and entitlement state.",
                        value: "Loading",
                        leadingIcon: "hourglass",
                        leadingIconColor: DS.textSecondary
                    )
                    CardDivider()
                    CardRow(
                        title: "Subscribe to Nodex",
                        subtitle: "Open the premium paywall.",
                        leadingIcon: "arrow.up.right.circle.fill",
                        leadingIconColor: DS.textSecondary,
                        action: { showPaywall = true }
                    )
                }

                CardDivider()
                CardRow(
                    title: "Manage Subscription",
                    subtitle: "Open the App Store subscription screen.",
                    leadingIcon: "rectangle.and.pencil.and.ellipsis",
                    leadingIconColor: DS.textSecondary,
                    action: {
                        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                            openURL(url)
                        }
                    })
                CardDivider()
                CardRow(
                    title: "Restore Purchases",
                    subtitle: "Recover access on this device.",
                    leadingIcon: "arrow.clockwise.circle.fill",
                    leadingIconColor: DS.textSecondary,
                    action: restoreSubscription
                )

            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
        }
    }

    func restoreSubscription() {
        Task {
            do {
                try await subscriptionManager.restore()
                if !subscriptionManager.isSubscribed {
                    subscriptionErrorMessage = "No active subscription found"
                    showSubscriptionError = true
                }
            } catch {
                subscriptionErrorMessage = error.localizedDescription
                showSubscriptionError = true
            }
        }
    }
}
