import StoreKit
import SwiftUI

/// Subscription paywall screen for Nodex
struct PaywallView: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss

    let onSubscribed: () -> Void

    #if DEV_UNLOCK
        @State private var devTapCount = 0
    #endif

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            // Header
            VStack(spacing: 12) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 64))
                    .foregroundStyle(.blue)
                    .onTapGesture {
                        handleDevTap()
                    }

                Text("Unlock Nodex")
                    .font(.title)
                    .fontWeight(.bold)
                    .onTapGesture {
                        handleDevTap()
                    }

                Text("Get unlimited access to all features")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Features included
            VStack(alignment: .leading, spacing: 12) {
                PaywallFeature(text: "Unlimited server monitoring")
                PaywallFeature(text: "Real-time metrics streaming")
                PaywallFeature(text: "Systemd service management")
                PaywallFeature(text: "Historical data retention")
                PaywallFeature(text: "Custom alert configuration")
                PaywallFeature(text: "All future updates")
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            // Pricing Card
            if let product = subscriptionManager.product {
                VStack(spacing: 8) {
                    // Trial badge
                    if product.subscription?.introductoryOffer != nil {
                        Text("7-DAY FREE TRIAL")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color.green)
                            .clipShape(Capsule())
                    }

                    Text(product.displayPrice + "/year")
                        .font(.title2)
                        .fontWeight(.semibold)

                    if product.subscription?.introductoryOffer != nil {
                        Text("Cancel anytime during trial")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
            }

            // Subscribe Button
            Button {
                Task {
                    do {
                        try await subscriptionManager.purchase()
                        if subscriptionManager.isSubscribed {
                            onSubscribed()
                        }
                    } catch {
                        // Error is handled by alert
                    }
                }
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Text(
                            subscriptionManager.product?.subscription?.introductoryOffer != nil
                                ? "Start Free Trial"
                                : "Subscribe Now")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(subscriptionManager.isLoading || subscriptionManager.product == nil)
            .padding(.horizontal, 24)

            // Restore Button
            Button("Restore Purchases") {
                Task {
                    do {
                        try await subscriptionManager.restore()
                        if subscriptionManager.isSubscribed {
                            onSubscribed()
                        }
                    } catch {
                        // Error is handled by alert
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            // Legal Links
            HStack(spacing: 16) {
                Link("Terms of Service", destination: URL(string: "https://example.com/terms")!)
                Text("•")
                    .foregroundStyle(.secondary)
                Link("Privacy Policy", destination: URL(string: "https://example.com/privacy")!)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemBackground))
        .alert(isPresented: .constant(false)) {
            Alert(title: Text("Error"))
        }
        .task {
            await subscriptionManager.loadProduct()
        }
    }

    private func handleDevTap() {
        #if DEV_UNLOCK
            devTapCount += 1
            if devTapCount >= 5 {
                // Secret unlock
                UserDefaults.standard.set(true, forKey: BuildGate.devUnlockKey)

                // Refresh subscription status to pick up the change
                Task {
                    await subscriptionManager.refreshStatus()
                    // Force a check and callback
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

private struct PaywallFeature: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.subheadline)
        }
    }
}
