import LocalAuthentication
import NodexCore
import SwiftUI

/// Root-level view that bootstraps subscription state without blocking core diagnostics.
struct ContentGate: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.appLock.enabled") private var appLockEnabled = false
    @State private var pendingPostOnboardingConnect = false
    @State private var appLockBackgroundedAt: Date?
    @State private var isAppLocked = false
    @State private var isAuthenticating = false
    @State private var appLockError: String?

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
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity.combined(with: .scale(scale: 0.97))
                    ))
            } else {
                RootTabView()
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 1.02)),
                        removal: .opacity
                    ))
            }
        }
        .animation(DS.contentReveal, value: hasCompletedOnboarding)
        .animation(DS.contentReveal, value: viewModel.hasAnyServers)
        .overlay {
            if isAppLocked {
                AppLockOverlay(
                    isAuthenticating: isAuthenticating,
                    errorMessage: appLockError,
                    onUnlock: authenticateAppLock
                )
                .transition(.opacity)
            }
        }
        .animation(DS.springSnappy, value: isAppLocked)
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
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if AppLockPolicy.shouldLock(
                    enabled: appLockEnabled,
                    backgroundedAt: appLockBackgroundedAt
                ) {
                    lockAndAuthenticate()
                }
            case .inactive, .background:
                appLockBackgroundedAt = Date()
            @unknown default:
                break
            }
        }
        .onChange(of: appLockEnabled) { _, enabled in
            if enabled {
                lockAndAuthenticate()
            } else {
                isAppLocked = false
                appLockError = nil
            }
        }
        .onAppear {
            if appLockEnabled {
                lockAndAuthenticate()
            }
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

    private func lockAndAuthenticate() {
        isAppLocked = true
        authenticateAppLock()
    }

    private func authenticateAppLock() {
        guard appLockEnabled else {
            isAppLocked = false
            return
        }
        guard !isAuthenticating else { return }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            appLockError = error?.localizedDescription ?? "Device authentication unavailable."
            return
        }

        isAuthenticating = true
        appLockError = nil
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Unlock Nodex"
        ) { success, authError in
            Task { @MainActor in
                isAuthenticating = false
                if success {
                    isAppLocked = false
                    appLockBackgroundedAt = nil
                    appLockError = nil
                } else {
                    appLockError = authError?.localizedDescription ?? "Authentication failed."
                }
            }
        }
    }
}

private struct AppLockOverlay: View {
    let isAuthenticating: Bool
    let errorMessage: String?
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: AppSpacing.l) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(DS.accentPrimary)
                    .symbolEffect(.pulse, options: .repeating, value: isAuthenticating)

                Text("Nodex Locked")
                    .font(DS.titleFont)
                    .foregroundStyle(DS.textPrimary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                        .multilineTextAlignment(.center)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                Button {
                    onUnlock()
                } label: {
                    if isAuthenticating {
                        ProgressView()
                            .tint(DS.textPrimary)
                    } else {
                        Label("Unlock", systemImage: "faceid")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DS.accentPrimary)
                .controlSize(.large)
                .disabled(isAuthenticating)
            }
            .padding(AppSpacing.xxl)
            .animation(DS.springSnappy, value: isAuthenticating)
            .animation(DS.microFade, value: errorMessage)
        }
        .ignoresSafeArea()
    }
}

/// Blocking root view shown when the SwiftData store cannot be opened. Nodex does
/// not fall back to an empty store, because that would hide saved servers and
/// host-key trust; nothing connects until Retry opens the store.
struct StoreUnavailableView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: AppSpacing.l) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(DS.destructive)

                Text("Saved Data Unavailable")
                    .font(DS.titleFont)
                    .foregroundStyle(DS.textPrimary)

                Text("Nodex could not open its saved servers and trusted host keys. Nothing has been deleted, and Nodex will not connect to any server until they load.")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)

                Button {
                    onRetry()
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(DS.accentPrimary)
                .controlSize(.large)
                .accessibilityIdentifier("storeUnavailable.retry")
            }
            .padding(AppSpacing.xxl)
        }
        .ignoresSafeArea()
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
            return "Container inventory, stats, and logs stay available. Premium unlocks faster control surfaces and future container power tools."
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
        case .active(let renewalDate):
            return (renewalDate.map { $0 > Date() } ?? true) ? .active : .inactive
        case .trial(let endDate):
            return endDate > Date() ? .trial : .inactive
        case .inactive:
            return .inactive
        }
    }
}
