import NodexCore
import SwiftUI

struct RootTabView: View {
    @Environment(AppViewModel.self) private var viewModel
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var showInitialSync = false
    @State private var initialSyncStart = Date.distantPast
    @State private var selectedTab: RootTab = .overview
    @State private var isToolbarRefreshing = false
    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            Group {
                if viewModel.servers.isEmpty {
                    OnboardingView(
                        draft: ServerDraft.prefilled(),
                        onComplete: handleOnboardingComplete
                    )
                } else {
                    RootTabShell(
                        selectedTab: $selectedTab,
                        isToolbarRefreshing: $isToolbarRefreshing
                    )
                }
            }
            if showInitialSync {
                InitialSyncOverlay(
                    startDate: initialSyncStart,
                    onRetry: { Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) } },
                    onComplete: {
                        withAnimation(DS.contentReveal) {
                            showInitialSync = false
                        }
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 1.02)))
                .zIndex(1)
            }
        }
        .animation(DS.contentReveal, value: showInitialSync)
        .animation(DS.springSnappy, value: viewModel.servers.isEmpty)
        .preferredColorScheme(colorSchemeOverride)
        .sensoryFeedback(viewModel.hapticEvent.sensoryFeedback, trigger: viewModel.hapticTrigger)
        .hostKeyPromptPresentation()
        .task { handleInitialTask(); consumePendingIntentRoute() }
        .onChange(of: selectedTab) { _, newValue in
            updateActiveTabSideEffects(for: newValue)
        }
        .modifier(NodexTelemetryModifier(tab: selectedTab, viewModel: viewModel, theme: themeSelection))
        .onChange(of: viewModel.shouldNavigateToSettings) { _, shouldNav in
            guard shouldNav else { return }
            selectedTab = .settings
            viewModel.shouldNavigateToSettings = false
        }
        .onChange(of: viewModel.connectionState) { _, _ in
            updateNetworkStreaming(for: selectedTab)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                viewModel.sceneDidBecomeActive()
                consumePendingIntentRoute()
            case .background:
                viewModel.sceneDidEnterBackground()
            case .inactive:
                viewModel.sceneDidBecomeInactive()
            @unknown default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            consumePendingIntentRoute()
        }
    }
    private func handleInitialTask() {
        if viewModel.shouldNavigateToSettings {
            selectedTab = .settings
            viewModel.shouldNavigateToSettings = false
        }
        viewModel.loadData()
        if viewModel.autoConnect, !viewModel.servers.isEmpty, viewModel.canConnectSelectedServer {
            initialSyncStart = Date()
            showInitialSync = true
            Task {
                try? await Task.sleep(nanoseconds: 100_000_000)
                await viewModel.connect()
            }
        }
        updateActiveTabSideEffects(for: selectedTab)
    }
    private func updateActiveTabSideEffects(for tab: RootTab) {
        updateNetworkStreaming(for: tab)
        viewModel.dockerTabActive = (tab == .docker)
    }
    private func updateNetworkStreaming(for tab: RootTab) {
        if tab != .network || viewModel.connectionState != .connected {
            Task { await viewModel.stopNetworkStreaming() }
        }
    }
    private func handleOnboardingComplete(_ result: ServerSetupResult) {
        viewModel.addServer(result.server)
        let decision = ServerAddFlowPolicy.decision(
            for: result,
            autoConnect: viewModel.autoConnect,
            connectionIssue: viewModel.connectionIssue(for: result.server),
            isDemoMode: viewModel.isDemoMode
        )
        if decision.shouldOpenSettings {
            viewModel.shouldNavigateToSettings = true
        }
        if decision.shouldConnect {
            initialSyncStart = Date()
            showInitialSync = true
            Task {
                await viewModel.connect(
                    assumeConnected: result.shouldConnect,
                    preservePrefetch: true
                )
            }
        }
    }
    private var colorSchemeOverride: ColorScheme? {
        switch themeSelection {
        case 1:
            return .light
        case 2:
            return .dark
        default:
            return nil
        }
    }
    private func consumePendingIntentRoute() {
        guard let route = NodexIntentRouteStore.consume() else { return }
        let targetTab = RootTab.fromIntentIdentifier(route.tabIdentifier)
        selectedTab = targetTab
        updateActiveTabSideEffects(for: targetTab)
        if let settingsToolIdentifier = route.settingsToolIdentifier {
            viewModel.pendingSettingsToolRoute = .init(
                identifier: settingsToolIdentifier,
                autoRun: route.settingsToolAutoRun,
                includeDocker: route.includeDockerInSupportBundle
            )
        }
        // A service or container route is armed only once the switch to its server has happened (issue #26 item 33).
        guard !isToolbarRefreshing, viewModel.hasAnyServers else {
            armContainerAndServiceRoutes(route)
            return
        }
        isToolbarRefreshing = true
        Task {
            defer { isToolbarRefreshing = false }
            await viewModel.performIntentRoute(
                serverID: route.serverID,
                shouldConnect: route.shouldConnect,
                shouldRefresh: route.shouldRefresh,
                scope: targetTab.refreshScope
            )
            armContainerAndServiceRoutes(route)
        }
    }

    /// Tags the route with the server selected now, or arms nothing when the route names another one.
    private func armContainerAndServiceRoutes(_ route: NodexIntentRoute) {
        guard let serverID = IntentRouteArming.armedServerID(
            requested: route.serverID, selected: viewModel.selectedServerID)
        else { return }
        if let serviceID = route.serviceID {
            viewModel.pendingServiceRoute = .init(
                serverID: serverID, serviceID: serviceID, actionIdentifier: route.serviceActionIdentifier)
        }
        if let containerID = route.containerID {
            viewModel.pendingContainerRoute = .init(
                serverID: serverID, containerID: containerID, actionIdentifier: route.containerActionIdentifier)
        }
    }
}
