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
                OnboardingFlow(
                    onComplete: { config, success in
                        Task {
                            viewModel.addServer(config)
                            hasCompletedOnboarding = true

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
                    PaywallView(
                        onSubscribed: {
                            showPaywall = false
                        },
                        onDemoMode: {
                            showPaywall = false
                            viewModel.enableDemoMode()
                        }
                    )
                    .interactiveDismissDisabled()
                }
            } else {
                RootTabView()
                    .fullScreenCover(isPresented: $showPaywall) {
                        PaywallView(
                            onSubscribed: { showPaywall = false },
                            onDemoMode: {
                                showPaywall = false
                                viewModel.enableDemoMode()
                            }
                        )
                        .interactiveDismissDisabled()
                    }
            }
        }
        .animation(.easeInOut, value: subscriptionManager.isSubscribed)
        .animation(.easeInOut, value: hasCompletedOnboarding)
        .onChange(of: subscriptionManager.status) { _, newStatus in
            if case .inactive = newStatus, !viewModel.isDemoMode, !BuildGate.isDevUnlocked {
                showPaywall = true
            } else if subscriptionManager.isSubscribed || viewModel.isDemoMode || BuildGate.isDevUnlocked {
                showPaywall = false
            }
        }
    }
}
