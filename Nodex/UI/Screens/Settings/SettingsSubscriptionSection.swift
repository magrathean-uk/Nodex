import StoreKit
import SwiftUI

extension SettingsView {
    var subscriptionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Subscription")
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
                    CardDivider()
                    CardRow(
                        title: "Manage Subscription",
                        leadingIcon: "rectangle.and.pencil.and.ellipsis",
                        leadingIconColor: DS.textSecondary,
                        action: {
                            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                                openURL(url)
                            }
                        }
                    )
                    CardDivider()
                    CardRow(
                        title: "Restore Purchases",
                        leadingIcon: "arrow.clockwise.circle.fill",
                        leadingIconColor: DS.textSecondary,
                        action: restoreSubscription
                    )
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
                value: "Active",
                leadingIcon: "checkmark.circle.fill",
                leadingIconColor: DS.success
            )
            if let date = renewalDate {
                CardDivider()
                CardRow(
                    title: "Renews",
                    value: date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)),
                    leadingIcon: "calendar",
                    leadingIconColor: DS.textSecondary
                )
            }

        case .trial(let endDate):
            CardRow(
                title: "Status",
                value: "Trial",
                leadingIcon: "sparkles",
                leadingIconColor: DS.accentPrimary
            )
            CardDivider()
            CardRow(
                title: "Trial ends",
                value: endDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)),
                leadingIcon: "calendar",
                leadingIconColor: DS.textSecondary
            )

        case .inactive:
            if let displayPrice = subscriptionManager.product?.displayPrice,
               let period = subscriptionManager.product?.subscription?.subscriptionPeriod {
                CardRow(
                    title: "Nodex",
                    value: "\(displayPrice) / \(periodDescription(period))",
                    leadingIcon: "creditcard",
                    leadingIconColor: DS.accentPrimary
                )
            } else {
                CardRow(
                    title: "Status",
                    value: "Inactive",
                    leadingIcon: "creditcard",
                    leadingIconColor: DS.textSecondary
                )
            }
            CardDivider()
            CardRow(
                title: "Subscribe",
                leadingIcon: "arrow.up.right.circle.fill",
                leadingIconColor: DS.accentPrimary,
                action: { showPaywall = true }
            )

        case .unknown:
            CardRow(
                title: "Status",
                value: "Loading…",
                leadingIcon: "hourglass",
                leadingIconColor: DS.textSecondary
            )
            CardDivider()
            CardRow(
                title: "Subscribe",
                leadingIcon: "arrow.up.right.circle.fill",
                leadingIconColor: DS.accentPrimary,
                action: { showPaywall = true }
            )
        }
    }

    func restoreSubscription() {
        Task {
            do {
                try await subscriptionManager.restore()
                if !subscriptionManager.isSubscribed {
                    subscriptionErrorMessage = "No active subscription found."
                    showSubscriptionError = true
                }
            } catch {
                subscriptionErrorMessage = error.localizedDescription
                showSubscriptionError = true
            }
        }
    }
}
