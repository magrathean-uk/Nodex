import LocalAuthentication
import NodexCore
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The App Lock state of this window; the default never locks or covers.
    @Entry var appLock = AppLockState(enabled: false)
}

/// Root-level onboarding and device-lock gate for the app.
struct ContentGate: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.appLock.enabled") private var appLockEnabled = false
    @State private var pendingPostOnboardingConnect = false
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0
    /// Read from the stored setting, so the first frame is already covered.
    @State private var appLock = AppLockState(
        enabled: UserDefaults.standard.bool(forKey: "com.nodex.appLock.enabled")
    )
    @State private var isAuthenticating = false
    @State private var appLockError: String?


    var body: some View {
        Group {
            if viewModel.serversLoadFailed {
                StoreUnavailableView(message: "The saved servers could not be read.", onRetry: viewModel.retryServerLoad)
            } else if !hasCompletedOnboarding || !viewModel.hasAnyServers {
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
        .alert(
            "Reset Incomplete",
            isPresented: Binding(get: { viewModel.isResetIncomplete }, set: { viewModel.isResetIncomplete = $0 })
        ) {
            // In a task: the alert clears the flag as it closes, and a second failure sets it again.
            Button("Try Again") { Task { retryReset() } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Some saved data could not be deleted. Credentials and preferences are gone.")
        }
        .environment(\.appLock, appLock)
        .disabled(appLock.isLocked)
        .accessibilityHidden(appLock.isCovered)
        .overlay {
            // Covers the first frame, before the window below exists.
            if appLock.isCovered {
                appLockCover
            }
        }
        .background {
            AppLockWindowPresenter(lock: appLock, style: appLockStyle, cover: appLockCover)
        }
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
                // A window that was not drawn in the background learns of a changed setting only here.
                appLock.setEnabled(appLockEnabled, at: .now)
                if appLock.sceneDidBecomeActive(at: .now) {
                    authenticateAppLock()
                }
            case .inactive, .background:
                // Whoever queued it under the lock left without unlocking.
                if phase == .background, appLock.isLocked { dropQueuedAction() }
                appLock.sceneDidLeaveActive(toBackground: phase == .background, at: .now)
            @unknown default:
                break
            }
        }
        .onChange(of: appLock.isCovered) { _, isCovered in
            // Nothing signs in to the other servers behind the cover.
            if isCovered { viewModel.cancelFleetCheck() }
        }
        .onChange(of: appLockEnabled) { _, enabled in
            // The settings screen stores a change only after the user authenticated, so this never asks again.
            appLock.setEnabled(enabled, at: .now)
            if !enabled { appLockError = nil }
            // The lock decides whether Siri and Shortcuts may list any names.
            NodexAppShortcuts.phraseNamesDidChange()
        }
        .onAppear {
            if appLock.isLocked {
                authenticateAppLock()
            }
        }
    }

    /// Settings, where Reset App is, may be out of reach: without servers the app shows onboarding.
    private func retryReset() {
        viewModel.resetAppData()
        hasCompletedOnboarding = !viewModel.servers.isEmpty
    }

    private var onboardingFlow: some View {
        OnboardingFlow(
            onComplete: { result in
                guard viewModel.addServer(result.server) else { return false }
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
                return true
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

    private var appLockCover: AppLockCover {
        AppLockCover(
            isLocked: appLock.isLocked,
            isAuthenticating: isAuthenticating,
            errorMessage: appLockError,
            onUnlock: authenticateAppLock
        )
    }

    /// The cover's own window does not inherit the theme chosen in the app's window.
    private var appLockStyle: UIUserInterfaceStyle {
        switch themeSelection {
        case 1: return .light
        case 2: return .dark
        default: return .unspecified
        }
    }

    /// A queued Shortcut can act on a server; an opened alert only shows its server and finding, so it waits.
    private func dropQueuedAction() {
        if let route = NodexIntentRouteStore.consume(), route.alertFindingID != nil {
            NodexIntentRouteStore.queue(route)
        }
    }

    private func authenticateAppLock() {
        guard appLockEnabled else {
            appLock.setEnabled(false, at: .now)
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
                    appLock.unlock(at: .now)
                    appLockError = nil
                } else {
                    appLockError = authError?.localizedDescription ?? "Authentication failed."
                    // A route queued by someone who could not authenticate must not run at the next unlock.
                    // An interruption by the system is no such refusal and keeps it.
                    switch (authError as? LAError)?.code {
                    case .userCancel:
                        dropQueuedAction()
                    case .authenticationFailed:
                        _ = NodexIntentRouteStore.consume()
                    default:
                        break
                    }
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

/// One request to confirm the device's owner, for what App Lock protects outside its own cover.
enum DeviceOwnerCheck {
    struct Failure: Sendable {
        let isPasscodeMissing: Bool
        let message: String

        init(_ error: NSError?, fallback: String) {
            isPasscodeMissing = AppLockFailure.isPasscodeMissing(error)
            message = error?.localizedDescription ?? fallback
        }
    }

    /// The symbol of the method that will be asked for. Without usable biometrics that is the passcode.
    static var symbolName: String {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return "lock.open" }
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        default: return "lock.open"
        }
    }

    /// `completion` gets nil after a success. It always runs later, never before this returns, so a switch that
    /// was refused moves back in an update of its own.
    @MainActor
    static func request(reason: String, completion: @escaping @MainActor (Failure?) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let failure = Failure(error, fallback: "Device authentication unavailable.")
            Task { completion(failure) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, authError in
            let failure = success ? nil : Failure(authError as NSError?, fallback: "Authentication failed.")
            Task { @MainActor in completion(failure) }
        }
    }
}

private struct AppLockCover: View {
    let isLocked: Bool
    let isAuthenticating: Bool
    let errorMessage: String?
    let onUnlock: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(isLocked ? "Nodex Locked" : "Nodex", systemImage: "lock.shield")
                .symbolEffect(.pulse, options: .repeating, value: isAuthenticating)
        } description: {
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(DS.destructive)
            }
        } actions: {
            if isLocked {
                Button {
                    onUnlock()
                } label: {
                    if isAuthenticating {
                        ProgressView()
                    } else {
                        Label("Unlock", systemImage: DeviceOwnerCheck.symbolName)
                    }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(isAuthenticating)
            }
        }
        .background(AppBackground())
        .accessibilityAddTraits(.isModal)
        .animation(DS.springSnappy, value: isAuthenticating)
        .animation(DS.microFade, value: errorMessage)
    }
}

/// Shows the cover in a window of its own: sheets, alerts and full-screen covers are drawn above any
/// overlay in the app's window.
private struct AppLockWindowPresenter: UIViewRepresentable {
    let lock: AppLockState
    let style: UIUserInterfaceStyle
    let cover: AppLockCover

    func makeUIView(context: Context) -> AppLockWindowAnchor {
        let anchor = AppLockWindowAnchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ anchor: AppLockWindowAnchor, context: Context) {
        anchor.presenter = self
        anchor.apply()
    }

    static func dismantleUIView(_ anchor: AppLockWindowAnchor, coordinator: ()) {
        anchor.removeCover()
    }
}

/// Sits in the app's window, so the cover lands in the same scene when the app has several windows.
private final class AppLockWindowAnchor: UIView {
    var presenter: AppLockWindowPresenter?
    private weak var appWindow: UIWindow?
    private var coverWindow: UIWindow?
    private var coverHost: UIHostingController<AppLockCover>?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
    }

    func apply() {
        if let window { appWindow = window }
        guard let presenter, presenter.lock.isCovered else {
            removeCover()
            return
        }
        guard let appWindow, let scene = appWindow.windowScene else { return }

        if let coverHost {
            coverHost.rootView = presenter.cover
        } else {
            let host = UIHostingController(rootView: presenter.cover)
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.accessibilityViewIsModal = true
            window.rootViewController = host
            coverHost = host
            coverWindow = window
        }
        coverWindow?.overrideUserInterfaceStyle = presenter.style
        coverWindow?.isHidden = false
        // Hides open sheets from VoiceOver too; they live in the app's window.
        appWindow.accessibilityElementsHidden = true
        if presenter.lock.isLocked { moveKeyboardInputToCover() }
    }

    /// Ends typing under the lock and sends keyboard shortcuts to the cover. Runs after the current view
    /// update, because ending an edit changes focus state.
    private func moveKeyboardInputToCover() {
        Task { [weak self] in
            guard let self, self.presenter?.lock.isLocked == true,
                let coverWindow = self.coverWindow, !coverWindow.isKeyWindow
            else { return }
            self.appWindow?.endEditing(true)
            coverWindow.makeKey()
        }
    }

    func removeCover() {
        guard let coverWindow else { return }
        appWindow?.accessibilityElementsHidden = false
        if coverWindow.isKeyWindow { appWindow?.makeKey() }
        coverWindow.isHidden = true
        self.coverWindow = nil
        coverHost = nil
    }
}

/// Blocking root view shown when the SwiftData store cannot be opened. Nodex does
/// not fall back to an empty store, because that would hide saved servers and
/// host-key trust; nothing connects until Retry opens the store. Once Retry has failed
/// too, the user can confirm moving the unreadable store aside for a new, empty one.
struct StoreUnavailableView: View {
    let message: String
    var offersNewStore = false
    let onRetry: () -> Void
    var onStartNewStore: () -> Void = {}
    @AppStorage("com.nodex.appLock.enabled") private var appLockEnabled = false
    @State private var isConfirmingNewStore = false
    @State private var newStoreRefusal: String?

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
            if let newStoreRefusal {
                Text("Nothing was moved. \(newStoreRefusal)")
                    .foregroundStyle(DS.destructive)
            }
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
            ContactSupportLink()
        }
        .confirmationDialog(
            "Start with empty data?",
            isPresented: $isConfirmingNewStore,
            titleVisibility: .visible
        ) {
            Button("Move Old Data and Start Empty", role: .destructive) {
                startNewStore()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You must add every server again, import your library keys again, and check every host key again. Metrics history starts empty. The data Nodex cannot open is moved to a dated folder inside the app and is not deleted, but Reset App and deleting the app delete it too.")
        }
        .background(AppBackground())
    }

    /// This screen lies outside App Lock's cover, so with App Lock on, only the device's owner may put the saved
    /// data out of reach.
    private func startNewStore() {
        newStoreRefusal = nil
        guard appLockEnabled else {
            onStartNewStore()
            return
        }
        DeviceOwnerCheck.request(reason: "Start with empty data") { failure in
            if let failure {
                newStoreRefusal = failure.message
            } else {
                onStartNewStore()
            }
        }
    }
}
