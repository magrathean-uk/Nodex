import NodexCore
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
            onComplete: { result in
                viewModel.addServer(result.server)
                hasCompletedOnboarding = true
                let connectionIssue = viewModel.connectionIssue(for: result.server)
                let decision = ServerAddFlowPolicy.decision(
                    for: result,
                    autoConnect: viewModel.autoConnect,
                    connectionIssue: connectionIssue,
                    isDemoMode: viewModel.isDemoMode
                )
                pendingPostOnboardingConnect = result.shouldConnect
                    && !viewModel.autoConnect
                    && decision.shouldConnect

                if decision.shouldOpenSettings {
                    viewModel.shouldNavigateToSettings = true
                }

                if shouldBootstrapSubscription {
                    Task { await subscriptionManager.bootstrap() }
                }
                runPendingConnectIfNeeded()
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
    static func evaluate(
        _ feature: PremiumFeature,
        status: SubscriptionManager.Status,
        isDemoMode: Bool,
        isDevUnlocked: Bool
    ) -> PremiumFeatureGateResult {
        let coreResult = PremiumGatePolicy.evaluate(
            feature.coreFeature,
            status: status.coreAccessStatus,
            isDemoMode: isDemoMode,
            isDevUnlocked: isDevUnlocked
        )
        return PremiumFeatureGateResult(feature: feature, coreResult: coreResult)
    }

    static func isUnlocked(
        _ feature: PremiumFeature,
        status: SubscriptionManager.Status,
        isDemoMode: Bool,
        isDevUnlocked: Bool
    ) -> Bool {
        evaluate(
            feature,
            status: status,
            isDemoMode: isDemoMode,
            isDevUnlocked: isDevUnlocked
        ).isUnlocked
    }
}

struct PremiumFeatureGateResult: Equatable {
    let feature: PremiumFeature
    private let coreResult: NodexCore.PremiumGateResult

    init(feature: PremiumFeature, coreResult: NodexCore.PremiumGateResult) {
        self.feature = feature
        self.coreResult = coreResult
    }

    var isUnlocked: Bool {
        coreResult.isUnlocked
    }

    var paywallAction: PremiumFeaturePaywallAction? {
        guard case .presentPaywall = coreResult.paywallAction else { return nil }
        return .presentPaywall(feature: feature)
    }
}

enum PremiumFeaturePaywallAction: Equatable {
    case presentPaywall(feature: PremiumFeature)
}

private extension PremiumFeature {
    var coreFeature: NodexCore.PremiumFeature {
        switch self {
        case .dockerOverview:
            return .dockerOverview
        case .dockerActions:
            return .dockerActions
        case .serviceActions:
            return .serviceActions
        case .historyExport:
            return .historyExport
        }
    }
}

private extension SubscriptionManager.Status {
    var coreAccessStatus: PremiumAccessStatus {
        switch self {
        case .unknown:
            return .unknown
        case .active:
            return .active
        case .trial:
            return .trial
        case .inactive:
            return .inactive
        }
    }
}
