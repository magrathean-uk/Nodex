import LocalAuthentication
import NodexCore
import SwiftUI

/// Root-level onboarding and device-lock gate for the app.
struct ContentGate: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.appLock.enabled") private var appLockEnabled = false
    @State private var pendingPostOnboardingConnect = false
    @State private var appLockBackgroundedAt: Date?
    @State private var isAppLocked = false
    @State private var isAuthenticating = false
    @State private var appLockError: String?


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
        .task {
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
