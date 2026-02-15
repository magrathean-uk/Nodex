import SwiftUI

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(AppViewModel.self) private var viewModel
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPaywall = false

    var body: some View {
        Group {
            if !hasCompletedOnboarding || !viewModel.hasAnyServers {
                // First launch or no servers: show onboarding
                // Note: OnboardingView already handles its own internal subscription step logic
                OnboardingFlow(
                    onComplete: { config, success in
                        Task {
                            // Add the new server
                            viewModel.addServer(config)

                            // Mark onboarding as complete
                            hasCompletedOnboarding = true

                            // If not subscribed (release build), show paywall
                            await subscriptionManager.refreshStatus()
                            if !subscriptionManager.isSubscribed && !viewModel.isDemoMode
                                && !BuildGate.isDevUnlocked
                            {
                                showPaywall = true
                            }
                        }
                    },
                    hasExistingServers: viewModel.hasAnyServers
                )
                .sheet(isPresented: $showPaywall) {
                    PaywallView {
                        // User subscribed successfully
                        showPaywall = false
                    }
                    .interactiveDismissDisabled()
                }
            } else if subscriptionManager.isSubscribed || viewModel.isDemoMode || BuildGate.isDevUnlocked {
                // Active subscription or DEBUG bypass -> Main App
                RootTabView()
            } else {
                // Lapsed subscription: show paywall
                PaywallView {
                    // Subscribed successfully
                }
            }
        }
        .animation(.easeInOut, value: subscriptionManager.isSubscribed)
        .animation(.easeInOut, value: hasCompletedOnboarding)
    }
}
