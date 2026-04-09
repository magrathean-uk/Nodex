import SwiftUI

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(AppViewModel.self) private var viewModel
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPaywall = false
    @State private var pendingPostOnboardingConnect = false

    private var shouldBootstrapSubscription: Bool {
        hasCompletedOnboarding
            && viewModel.hasAnyServers
            && !viewModel.isDemoMode
            && !BuildGate.isDevUnlocked
    }

    private var canAccessWithoutPaywall: Bool {
        viewModel.isDemoMode || BuildGate.isDevUnlocked || subscriptionManager.isSubscribed
    }

    private var selectedServerNeedsSetup: Bool {
        guard hasCompletedOnboarding, viewModel.hasAnyServers else { return false }
        return viewModel.connectionIssue(for: viewModel.hostConfig) != nil
    }

    var body: some View {
        Group {
            if !hasCompletedOnboarding || !viewModel.hasAnyServers {
                onboardingFlow
            } else if shouldBootstrapSubscription && !subscriptionManager.didResolveInitialState {
                AccessGateLoadingView()
            } else {
                rootContent
            }
        }
        .animation(.easeInOut, value: subscriptionManager.isSubscribed)
        .animation(.easeInOut, value: hasCompletedOnboarding)
        .task(id: shouldBootstrapSubscription) {
            if shouldBootstrapSubscription {
                await subscriptionManager.bootstrap()
                syncPaywallPresentation()
                runPendingConnectIfNeeded()
            } else {
                showPaywall = false
                runPendingConnectIfNeeded()
            }
        }
        .onChange(of: subscriptionManager.status) { _, _ in
            syncPaywallPresentation()
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.isDemoMode) { _, _ in
            syncPaywallPresentation()
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.selectedServerID) { _, _ in
            syncPaywallPresentation()
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.hostConfig) { _, _ in
            syncPaywallPresentation()
            runPendingConnectIfNeeded()
        }
    }

    private var onboardingFlow: some View {
        OnboardingFlow(
            onComplete: { config, success in
                Task {
                    viewModel.addServer(config)
                    hasCompletedOnboarding = true
                    pendingPostOnboardingConnect = success
                        && !viewModel.autoConnect
                        && viewModel.connectionIssue(for: config) == nil

                    if viewModel.connectionIssue(for: config) != nil {
                        viewModel.shouldNavigateToSettings = true
                    }

                    await subscriptionManager.bootstrap()
                    syncPaywallPresentation()
                    runPendingConnectIfNeeded()
                }
            },
            hasExistingServers: viewModel.hasAnyServers
        )
        .sheet(isPresented: $showPaywall) {
            paywallView
        }
    }

    private var rootContent: some View {
        RootTabView()
            .fullScreenCover(isPresented: $showPaywall) {
                paywallView
            }
    }

    private var paywallView: some View {
        PaywallView(
            onSubscribed: {
                showPaywall = false
                runPendingConnectIfNeeded()
            },
            isAccessGatePresentation: true,
            onDemoMode: {
                showPaywall = false
                viewModel.enableDemoMode()
                runPendingConnectIfNeeded()
            }
        )
        .interactiveDismissDisabled()
    }

    private func syncPaywallPresentation() {
        showPaywall = SubscriptionGatePolicy.shouldShowPaywall(
            hasCompletedOnboarding: hasCompletedOnboarding,
            hasServers: viewModel.hasAnyServers,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked,
            didResolveInitialState: subscriptionManager.didResolveInitialState,
            status: subscriptionManager.status,
            selectedServerNeedsSetup: selectedServerNeedsSetup
        )
    }

    private func runPendingConnectIfNeeded() {
        guard pendingPostOnboardingConnect else { return }
        guard hasCompletedOnboarding, viewModel.hasAnyServers else { return }
        guard viewModel.canConnectSelectedServer else {
            pendingPostOnboardingConnect = false
            return
        }
        guard !shouldBootstrapSubscription || canAccessWithoutPaywall else { return }

        pendingPostOnboardingConnect = false
        Task {
            await viewModel.connect(assumeConnected: true, preservePrefetch: true)
        }
    }
}

private struct AccessGateLoadingView: View {
    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: DS.sectionSpacing) {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Checking subscription…")
                        .font(DS.titleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text("Restoring your access state before Nodex opens.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .glassCard(padding: 22)

                Text("This usually takes a moment.")
                    .font(.caption)
                    .foregroundStyle(DS.textTertiary)
            }
            .contentColumn(maxWidth: 440)
            .padding(.horizontal, DS.screenPadding)
        }
    }
}

private enum SubscriptionGatePolicy {
    static func shouldShowPaywall(
        hasCompletedOnboarding: Bool,
        hasServers: Bool,
        isDemoMode: Bool,
        isDevUnlocked: Bool,
        didResolveInitialState: Bool,
        status: SubscriptionManager.Status,
        selectedServerNeedsSetup: Bool
    ) -> Bool {
        guard hasCompletedOnboarding, hasServers else { return false }
        guard !isDemoMode, !isDevUnlocked else { return false }
        guard didResolveInitialState else { return false }
        guard !selectedServerNeedsSetup else { return false }

        switch status {
        case .inactive:
            return true
        case .unknown, .active, .trial:
            return false
        }
    }
}
