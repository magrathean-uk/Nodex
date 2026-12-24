import NodexCore
import SwiftData
import SwiftUI
@main
@MainActor
struct NodexApp: App {
    @State private var storeController: PersistentStoreController
    @State private var viewModel: AppViewModel
    /// Of all windows together: active while any of them is.
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UITestBootstrap.prepareProcess()
        NodexTelemetry.start()
        // Reports and exports of an earlier run have been shared or given up.
        ExportFolder.temporary.removeAll()
        ExportFolder.temporary.removeLooseExports()

        let viewModel = AppViewModel()
        _viewModel = State(initialValue: viewModel)

        let storeController = PersistentStoreController()
        _storeController = State(initialValue: storeController)
        if let container = storeController.load() {
            Self.attach(container, to: viewModel)
        }
        NotificationService.shared.activate()
    }

    /// Wires every store to the opened container. Until this runs the trust store
    /// stays unconfigured, so SSHClient refuses to connect.
    private static func attach(_ container: ModelContainer, to viewModel: AppViewModel) {
        let context = container.mainContext
        DataMigration.migrateIfNeeded(context: context)
        UITestBootstrap.resetPersistentStateIfNeeded(using: container)

        viewModel.setModelContext(context)
        viewModel.removeSettingsOfMissingServers()
        MetricsStore.shared.setModelContext(context)
        KnownHostsStore.shared.configure(context: context)
        SSHKeyStore.shared.configure(context: context)
        // After both lists are loaded, and before any screen can write a new item.
        KeychainHousekeeping.run(
            servers: viewModel.servers, serversLoadFailed: viewModel.serversLoadFailed, keyStore: SSHKeyStore.shared)
        ServerSetupCoordinator().removeInterruptedTestCredentials()
    }

    private func retryStoreLoad() {
        if let container = storeController.load() {
            Self.attach(container, to: viewModel)
        }
    }

    /// Runs only from the confirmation on the store screen.
    private func startNewStore() {
        if let container = storeController.startNewStore() {
            Self.attach(container, to: viewModel)
        }
    }

    var body: some Scene {
        WindowGroup {
            switch storeController.state {
            case .ready(let container):
                ContentGate()
                    .environment(viewModel)
                    .environment(HostKeyPromptCenter.shared)
                    .modelContainer(container)
                    .onOpenURL { url in
                        // Without a server there is nothing to list, and onboarding is on screen.
                        guard HealthWidgetLink.opensBackgroundChecks(url), viewModel.hasAnyServers else { return }
                        NodexIntentRouteStore.queue(.backgroundChecks)
                    }
            case .unavailable(let message):
                StoreUnavailableView(
                    message: message,
                    offersNewStore: storeController.offersNewStore,
                    onRetry: retryStoreLoad,
                    onStartNewStore: startNewStore
                )
            case .notLoaded:
                ProgressView()
            }
        }
        // Here and not in the window: closing one iPad window must not stop monitoring in the others. A window
        // reports its own return (RootTabView), because App Lock may still cover it.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: viewModel.sceneDidEnterBackground()
            case .inactive: viewModel.sceneDidBecomeInactive()
            default: break
            }
        }
        // Here as well, so that onboarding and the store screen count as opening the app. A launch in the background
        // never becomes active.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { NodexTelemetry.sceneBecameActive() }
        }
        .backgroundTask(.appRefresh(AppViewModel.backgroundHealthCheckTaskID)) { @MainActor in
            await viewModel.runBackgroundHealthCheck()
        }
    }}
