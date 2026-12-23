import NodexCore
import SwiftUI

struct RootTabView: View {
    @Environment(AppViewModel.self) private var viewModel
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appLock) private var appLock
    @State private var didRunInitialTask = false
    @State private var isActivationHeld = false  // Became active under the App Lock cover; runs once it clears.
    @State private var showInitialSync = false
    @State private var initialSyncStart = Date.distantPast
    /// Identifies the current first-connection attempt; a completion from an older one is ignored.
    @State private var initialSyncAttempt = UUID()
    @State private var selectedTab: RootTab = .overview
    /// Busy refreshes by server and scope; a spinner never moves to another tab or server.
    @State private var refreshes = ScopedBusyTracker<AppViewModel.RefreshScope>()
    private var isToolbarRefreshing: Bool { !refreshes.isIdle }
    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            Group {
                if viewModel.servers.isEmpty {
                    OnboardingView(
                        onComplete: handleOnboardingComplete
                    )
                } else {
                    RootTabShell(
                        selectedTab: $selectedTab,
                        refreshes: $refreshes
                    )
                }
            }
            if showInitialSync {
                let attempt = initialSyncAttempt
                InitialSyncOverlay(
                    startDate: initialSyncStart,
                    onRetry: {
                        // Connected: the attempt goes on, or the reading that is on its way would not count.
                        if viewModel.connectionState != .connected { beginInitialSync() }
                        Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryInitialSync(serverID: serverID) }
                    },
                    onSettings: {
                        viewModel.shouldNavigateToSettings = true
                        showInitialSync = false
                    },
                    onComplete: {
                        guard attempt == initialSyncAttempt else { return }
                        withAnimation(DS.contentReveal) {
                            showInitialSync = false
                        }
                    }
                )
                .id(attempt)
                .transition(.opacity.combined(with: .scale(scale: 1.02)))
                .zIndex(1)
            }
        }
        .animation(DS.contentReveal, value: showInitialSync)
        .animation(DS.springSnappy, value: viewModel.servers.isEmpty)
        .preferredColorScheme(colorSchemeOverride)
        .sensoryFeedback(viewModel.hapticEvent.sensoryFeedback, trigger: viewModel.hapticTrigger)
        .hostKeyPromptPresentation()
        .task(id: appLock.isCovered) { if !appLock.isCovered { resumeAfterCover() } }
        .onChange(of: isToolbarRefreshing) { _, busy in
            if !busy { consumePendingIntentRoute() }
        }
        .alert(
            viewModel.intentRouteNotice?.title ?? "",
            isPresented: Binding(
                get: { viewModel.intentRouteNotice != nil },
                set: { if !$0 { viewModel.intentRouteNotice = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.intentRouteNotice?.message ?? "")
        }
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
        .onChange(of: viewModel.selectedServerID) { _, _ in
            if showInitialSync { beginInitialSync() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            // The other phases count only once no window is active, so NodexApp handles them.
            guard newPhase == .active else { return }
            viewModel.cancelBackgroundDisconnect()
            if appLock.isCovered { isActivationHeld = true } else { handleActivation() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            consumePendingIntentRoute()
        }
    }
    private func resumeAfterCover() {
        if !didRunInitialTask { didRunInitialTask = true; handleInitialTask() }
        if isActivationHeld { handleActivation() } else { consumePendingIntentRoute() }
    }
    private func handleActivation() {
        isActivationHeld = false
        if showInitialSync, viewModel.connectionState != .connected { beginInitialSync() }
        viewModel.sceneDidBecomeActive()
        consumePendingIntentRoute()
    }
    private func handleInitialTask() {
        if viewModel.shouldNavigateToSettings {
            selectedTab = .settings
            viewModel.shouldNavigateToSettings = false
        }
        if scenePhase == .active { viewModel.screensAreInFront() }
        viewModel.loadData()
        // A second window can open on a server that is connected already.
        if viewModel.autoConnect, !viewModel.servers.isEmpty, viewModel.canConnectSelectedServer,
            viewModel.connectionState != .connected
        {
            if !viewModel.isDemoMode { beginInitialSync() }
            Task {
                try? await Task.sleep(nanoseconds: 100_000_000)
                await viewModel.connectAutomatically()
            }
        }
        updateActiveTabSideEffects(for: selectedTab)
    }
    /// Starts a new attempt: a retry, a switch or a return from the background never inherits the previous one.
    private func beginInitialSync() {
        initialSyncStart = Date()
        initialSyncAttempt = UUID()
        showInitialSync = true
    }

    private func updateActiveTabSideEffects(for tab: RootTab) {
        updateNetworkStreaming(for: tab)
        viewModel.dockerTabActive = (tab == .docker)
    }
    private func updateNetworkStreaming(for tab: RootTab) {
        if tab != .network {
            Task { await viewModel.endNetworkStreaming() }
        } else if viewModel.connectionState == .connected {
            viewModel.resumeNetworkStreaming()
        } else {
            Task { await viewModel.stopNetworkStreaming() }
        }
    }
    /// False keeps onboarding open: the server could not be saved.
    private func handleOnboardingComplete(_ result: ServerSetupResult) -> Bool {
        guard viewModel.addServer(result.server) else { return false }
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
            beginInitialSync()
            Task {
                await viewModel.connect(
                    assumeConnected: result.shouldConnect,
                    preservePrefetch: true
                )
            }
        }
        return true
    }
    private var colorSchemeOverride: ColorScheme? {
        switch themeSelection {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }
    private func consumePendingIntentRoute() {
        // A busy refresh leaves the route queued, so it is not lost before the switch (issue #35), and so does the
        // App Lock cover. `onChange(of: isToolbarRefreshing)` or `resumeAfterCover` consumes it afterwards.
        guard !appLock.isCovered, !isToolbarRefreshing, NodexIntentRouteStore.hasPending else { return }
        guard let route = NodexIntentRouteStore.consume() else { return }
        let targetTab = RootTab.fromIntentIdentifier(route.tabIdentifier)
        selectedTab = targetTab
        updateActiveTabSideEffects(for: targetTab)
        // An opened alert is explained before the connection starts: its server is often the one that is down.
        if let alertFindingID = route.alertFindingID {
            viewModel.presentAlertOpen(route, findingID: alertFindingID)
        }
        guard viewModel.hasAnyServers else {
            finishIntentRoute(route)
            return
        }
        let busyServer = route.serverID ?? viewModel.selectedServerID
        let busyScope = targetTab.refreshScope
        refreshes.begin(server: busyServer, scope: busyScope)
        Task {
            defer { refreshes.end(server: busyServer, scope: busyScope) }
            await viewModel.performIntentRoute(
                serverID: route.serverID,
                shouldConnect: route.shouldConnect,
                shouldRefresh: route.shouldRefresh,
                scope: targetTab.refreshScope
            )
            finishIntentRoute(route, target: await viewModel.routeTarget(for: route))
        }
    }

    /// Arms the route's tool, service and container destinations only for the server selected after the switch,
    /// or tells the user why nothing ran. Nothing falls back to the previous selection (issues #26 item 33, #35).
    private func finishIntentRoute(_ route: NodexIntentRoute, target: IntentRouteTarget = .ready) {
        // An opened alert was already explained and arms nothing.
        guard route.alertFindingID == nil else { return }
        let outcome = IntentRouteOutcome.resolve(
            requested: route.serverID,
            selected: viewModel.selectedServerID,
            available: Set(viewModel.servers.map(\.id))
        )
        guard case .armed(let serverID) = outcome else {
            let promisedSomething = route.serverID != nil || route.settingsToolIdentifier != nil
                || route.serviceID != nil || route.containerID != nil
            if promisedSomething, let message = outcome.userMessage {
                viewModel.intentRouteNotice = .init(title: "Shortcut did not run", message: message)
            }
            return
        }
        if let name = route.serviceID ?? route.containerID, target != .ready {
            viewModel.explainUnopenedRoute(to: name, on: serverID, target: target)
            return
        }
        if let settingsToolIdentifier = route.settingsToolIdentifier {
            viewModel.pendingSettingsToolRoute = .init(
                serverID: serverID,
                identifier: settingsToolIdentifier,
                autoRun: route.settingsToolAutoRun,
                includeDocker: route.includeDockerInSupportBundle
            )
        }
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
