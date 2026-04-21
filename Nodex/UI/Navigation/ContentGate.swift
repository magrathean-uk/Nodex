import SwiftUI

/// Root-level view that bootstraps subscription state without blocking core diagnostics.
struct ContentGate: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(AppViewModel.self) private var viewModel
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var pendingPostOnboardingConnect = false

    private var shouldBootstrapSubscription: Bool {
        hasCompletedOnboarding
            && viewModel.hasAnyServers
            && !viewModel.isDemoMode
            && !BuildGate.isDevUnlocked
    }

    var body: some View {
        Group {
            if !hasCompletedOnboarding || !viewModel.hasAnyServers {
                onboardingFlow
            } else {
                RootTabView()
            }
        }
        .task(id: shouldBootstrapSubscription) {
            if shouldBootstrapSubscription {
                await subscriptionManager.bootstrap()
            }
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.isDemoMode) { _, _ in
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.selectedServerID) { _, _ in
            runPendingConnectIfNeeded()
        }
        .onChange(of: viewModel.hostConfig) { _, _ in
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

                    if shouldBootstrapSubscription {
                        await subscriptionManager.bootstrap()
                    }
                    runPendingConnectIfNeeded()
                }
            },
            hasExistingServers: viewModel.hasAnyServers
        )
    }

    private func runPendingConnectIfNeeded() {
        guard pendingPostOnboardingConnect else { return }
        guard hasCompletedOnboarding, viewModel.hasAnyServers else { return }
        guard viewModel.canConnectSelectedServer else {
            pendingPostOnboardingConnect = false
            return
        }

        pendingPostOnboardingConnect = false
        Task {
            await viewModel.connect(assumeConnected: true, preservePrefetch: true)
        }
    }
}

enum PremiumFeature: String, CaseIterable {
    case dockerOverview
    case dockerActions
    case serviceActions
    case historyExport

    var title: String {
        switch self {
        case .dockerOverview:
            return "Docker & Podman"
        case .dockerActions:
            return "Container actions"
        case .serviceActions:
            return "Service control"
        case .historyExport:
            return "History export"
        }
    }

    var lockedMessage: String {
        switch self {
        case .dockerOverview:
            return "Core diagnostics stay available. Premium unlocks the Docker and Podman workspace."
        case .dockerActions:
            return "Premium is required to start, stop, restart, or remove containers from Nodex."
        case .serviceActions:
            return "Premium is required to run remote service actions. Status and diagnostics remain available."
        case .historyExport:
            return "Premium is required to export captured history as CSV. Trend charts remain available."
        }
    }
}

enum PremiumFeatureAccessPolicy {
    static func isUnlocked(
        _ feature: PremiumFeature,
        status: SubscriptionManager.Status,
        isDemoMode: Bool,
        isDevUnlocked: Bool
    ) -> Bool {
        if isDemoMode || isDevUnlocked {
            return true
        }

        switch status {
        case .active, .trial:
            return true
        case .unknown, .inactive:
            return false
        }
    }
}
