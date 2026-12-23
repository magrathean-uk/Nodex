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
                // The settings screen stores true only after the user authenticated, so do not ask again.
                appLockBackgroundedAt = nil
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
            appLockError = AppLockFailure.isPasscodeMissing(error)
                ? "App Lock needs a device passcode, and this device has none. Set a passcode in the Settings app, then return here and tap Unlock."
                : error?.localizedDescription ?? "Device authentication unavailable."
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

enum AppLockFailure {
    /// True when the device has no passcode, so no device authentication can succeed until one is set.
    static func isPasscodeMissing(_ error: NSError?) -> Bool {
        error?.domain == LAError.errorDomain && error?.code == LAError.Code.passcodeNotSet.rawValue
    }
}

private struct AppLockOverlay: View {
    let isAuthenticating: Bool
    let errorMessage: String?
    let onUnlock: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Nodex Locked", systemImage: "lock.shield")
                .symbolEffect(.pulse, options: .repeating, value: isAuthenticating)
        } description: {
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(DS.destructive)
            }
        } actions: {
            Button {
                onUnlock()
            } label: {
                if isAuthenticating {
                    ProgressView()
                } else {
                    Label("Unlock", systemImage: "faceid")
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(isAuthenticating)
        }
        .background(AppBackground())
        .animation(DS.springSnappy, value: isAuthenticating)
        .animation(DS.microFade, value: errorMessage)
    }
}

/// Blocking root view shown when the SwiftData store cannot be opened. Nodex does
/// not fall back to an empty store, because that would hide saved servers and
/// host-key trust; nothing connects until Retry opens the store. Once Retry has failed
/// too, the user can confirm moving the unreadable store aside for a new, empty one.
struct StoreUnavailableView: View {
    let message: String
    let offersNewStore: Bool
    let onRetry: () -> Void
    let onStartNewStore: () -> Void
    @State private var isConfirmingNewStore = false

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Saved Data Unavailable")
            } icon: {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(DS.destructive)
            }
        } description: {
            Text("Nodex could not open its saved servers and trusted host keys. Nothing has been deleted, and monitoring is unavailable because Nodex will not connect to any server until they load. Retry opens them again.")
            if offersNewStore {
                Text("If Retry keeps failing, a later version of Nodex may still open this data. To use Nodex before then, start with new, empty data.")
            }
            Text(message)
                .font(.footnote)
                .textSelection(.enabled)
        } actions: {
            Button {
                onRetry()
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("storeUnavailable.retry")
            if offersNewStore {
                Button("Start with Empty Data…", role: .destructive) {
                    isConfirmingNewStore = true
                }
                .accessibilityIdentifier("storeUnavailable.startNew")
            }
        }
        .confirmationDialog(
            "Start with empty data?",
            isPresented: $isConfirmingNewStore,
            titleVisibility: .visible
        ) {
            Button("Move Old Data and Start Empty", role: .destructive) {
                onStartNewStore()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You must add every server again, import your library keys again, and check every host key again. Metrics history starts empty. The data Nodex cannot open is moved to a dated folder inside the app and is not deleted, but deleting the app deletes it too.")
        }
        .background(AppBackground())
    }
}
