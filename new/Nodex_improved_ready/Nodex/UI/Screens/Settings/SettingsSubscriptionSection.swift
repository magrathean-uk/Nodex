import StoreKit
import SwiftUI

extension SettingsView {
    var subscriptionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Subscription")
            Card {
                switch subscriptionManager.status {
                case .active(let renewalDate):
                    CardRow(title: "Status", value: "Active")
                    if let date = renewalDate {
                        CardDivider()
                        CardRow(
                            title: "Renews On",
                            value: date.formatted(
                                Date.FormatStyle(date: .abbreviated, time: .omitted))
                        )
                    }

                case .trial(let endDate):
                    CardRow(title: "Status", value: "Trial")
                    CardDivider()
                    CardRow(
                        title: "Ends On",
                        value: endDate.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .omitted))
                    )

                case .inactive:
                    CardRow(title: "Status", value: "Inactive")
                    CardDivider()
                    CardRow(title: "Subscribe to Nodex", action: { showPaywall = true })

                case .unknown:
                    CardRow(title: "Status", value: "Unknown")
                    CardDivider()
                    CardRow(title: "Subscribe to Nodex", action: { showPaywall = true })
                }

                CardDivider()
                CardRow(
                    title: "Manage Subscription",
                    action: {
                        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                            openURL(url)
                        }
                    })
                CardDivider()
                CardRow(title: "Restore Purchases", action: restoreSubscription)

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
