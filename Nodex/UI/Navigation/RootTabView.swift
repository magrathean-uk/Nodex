//
//  RootTabView.swift
//  Nodex
//

import SwiftUI

struct RootTabView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(HostKeyPromptCenter.self) private var hostKeyPromptCenter
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var showInitialSync = false
    @State private var initialSyncStart = Date.distantPast
    @State private var selectedTab: RootTab = .overview
    @State private var isToolbarRefreshing = false

    private enum RootTab: Hashable, CaseIterable {
        case overview
        case network
        case services
        case docker
        case settings
    }

    var body: some View {
        ZStack {
            AppBackground()
                .ignoresSafeArea()

            Group {
                if viewModel.servers.isEmpty {
                    OnboardingView(
                        draft: ServerDraft.prefilled(),
                        onComplete: handleOnboardingComplete
                    )
                } else {
                    mainTabs
                }
            }
            
            if showInitialSync && !BuildGate.isDevUnlocked {
                InitialSyncOverlay(
                    startDate: initialSyncStart,
                    onRetry: {
                        Task { await viewModel.connect() }
                    },
                    onComplete: {
                        showInitialSync = false
                    }
                )
                .transition(.opacity)
            }
        }
        .preferredColorScheme(colorSchemeOverride)
        .sensoryFeedback(viewModel.hapticEvent.sensoryFeedback, trigger: viewModel.hapticTrigger)
        .sheet(
            item: Binding(
                get: { hostKeyPromptCenter.activePrompt },
                set: { newValue in
                    if newValue == nil, let current = hostKeyPromptCenter.activePrompt {
                        hostKeyPromptCenter.respondToPrompt(id: current.id, trust: false)
                    }
                }
            )
        ) { prompt in
            HostKeyTrustPromptView(prompt: prompt)
        }
        .alert(
            item: Binding(
                get: { hostKeyPromptCenter.activeMismatch },
                set: { _ in hostKeyPromptCenter.clearMismatch() }
            )
        ) { alert in
            Alert(
                title: Text("Host key changed"),
                message: Text("""
The host key for \(alert.host):\(alert.port) no longer matches what was previously trusted.
Old: \(alert.oldFingerprint)
New: \(alert.newFingerprint)
Verify the server before trusting the new key. Remove saved host key only after confirming the fingerprint out of band.
"""),
                primaryButton: .destructive(Text("Remove saved host key")) {
                    do {
                        try KnownHostsStore.shared.remove(
                            host: alert.host,
                            port: alert.port,
                            username: alert.username
                        )
                    } catch {
                        // Best-effort; user can retry.
                    }
                },
                secondaryButton: .cancel()
            )
        }
        .task {
            if viewModel.shouldNavigateToSettings {
                selectedTab = .settings
                viewModel.shouldNavigateToSettings = false
            }

            viewModel.loadData()
            if viewModel.autoConnect,
                !viewModel.servers.isEmpty,
                viewModel.canConnectSelectedServer
            {
                initialSyncStart = Date()
                showInitialSync = true
                try? await Task.sleep(nanoseconds: 100_000_000)
                await viewModel.connect()
            }
            updateNetworkStreaming(for: selectedTab)
            viewModel.dockerTabActive = (selectedTab == .docker)
        }
        .onChange(of: selectedTab) { old, newValue in
            updateNetworkStreaming(for: newValue)
            viewModel.dockerTabActive = (newValue == .docker)
        }
        .onChange(of: viewModel.shouldNavigateToSettings) { _, shouldNav in
            if shouldNav {
                selectedTab = .settings
                viewModel.shouldNavigateToSettings = false
            }
        }
        .onChange(of: viewModel.connectionState) { old, _ in
            updateNetworkStreaming(for: selectedTab)
        }
        .onChange(of: scenePhase) { old, newPhase in
            switch newPhase {
            case .active:
                viewModel.sceneDidBecomeActive()
            case .background:
                viewModel.sceneDidEnterBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
    
    private func updateNetworkStreaming(for tab: RootTab) {
        if tab != .network || viewModel.connectionState != .connected {
            Task { await viewModel.stopNetworkStreaming() }
        }
    }
    
    private func handleOnboardingComplete(_ server: HostConfig, shouldConnect: Bool) {
        viewModel.addServer(server)
        let shouldAutoConnect = (shouldConnect || viewModel.autoConnect)
            && viewModel.connectionIssue(for: server) == nil
        if shouldAutoConnect {
            initialSyncStart = Date()
            showInitialSync = true
            Task { await viewModel.connect(assumeConnected: shouldConnect, preservePrefetch: true) }
        }
    }
    
    private var colorSchemeOverride: ColorScheme? {
        switch themeSelection {
        case 1:
            return .light
        case 2:
            return .dark
        default:
            return nil // System
        }
    }

    private var mainTabs: some View {
        let tabs = TabView(selection: $selectedTab) {
            Tab("Overview", systemImage: "house.fill", value: RootTab.overview) {
                tabRoot(for: .overview) { OverviewView() }
            }
            Tab("Network", systemImage: "wave.3.right", value: RootTab.network) {
                tabRoot(for: .network) { NetworkView() }
            }
            Tab("Services", systemImage: "gearshape.2.fill", value: RootTab.services) {
                tabRoot(for: .services) { ServicesView() }
            }
            Tab("Docker", systemImage: "shippingbox.fill", value: RootTab.docker) {
                tabRoot(for: .docker) { DockerView() }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: RootTab.settings) {
                tabRoot(for: .settings) { SettingsView(viewModel: viewModel) }
            }
        }
        .tint(.primary)

        return Group {
            if horizontalSizeClass == .regular {
                tabs.tabViewStyle(.sidebarAdaptable)
            } else {
                tabs
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tabRoot<Content: View>(for tab: RootTab, @ViewBuilder content: () -> Content)
        -> some View
    {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 8) {
                            refreshToolbarButton(for: tab)
                            serverSwitcherMenu
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private func refreshToolbarButton(for tab: RootTab) -> some View {
        Button {
            guard !isToolbarRefreshing else { return }
            isToolbarRefreshing = true
            Task {
                if viewModel.connectionState == .connected {
                    await viewModel.refreshNow(scope: refreshScope(for: tab))
                } else {
                    await viewModel.connect()
                }
                isToolbarRefreshing = false
            }
        } label: {
            if isToolbarRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .disabled(isToolbarRefreshing)
        .accessibilityLabel("Refresh")
    }

    @ViewBuilder
    private var serverSwitcherMenu: some View {
        Menu {
            if !favoriteServers.isEmpty {
                Section("Favorites") {
                    ForEach(favoriteServers) { server in
                        serverSwitchButton(server)
                    }
                }
            }

            Section("All Servers") {
                ForEach(viewModel.serversSortedForSwitcher) { server in
                    serverSwitchButton(server)
                }
            }

            if let selectedID = viewModel.selectedServerID {
                Button {
                    viewModel.toggleFavoriteServer(selectedID)
                } label: {
                    Label(
                        viewModel.isFavoriteServer(selectedID)
                            ? "Remove Current from Favorites" : "Favorite Current Server",
                        systemImage: viewModel.isFavoriteServer(selectedID) ? "star.slash" : "star"
                    )
                }
            }
        } label: {
            Image(systemName: "server.rack")
        }
        .labelStyle(.iconOnly)
        .frame(width: 36, height: 36)
        .accessibilityLabel("Switch Server")
    }

    private func serverSwitchButton(_ server: HostConfig) -> some View {
        Button {
            Task { await viewModel.switchServerAndReconnect(server.id) }
        } label: {
            if server.id == viewModel.selectedServerID {
                Label(server.displayName, systemImage: "checkmark.circle.fill")
            } else if viewModel.isFavoriteServer(server.id) {
                Label(server.displayName, systemImage: "star.fill")
            } else {
                Label(server.displayName, systemImage: "server.rack")
            }
        }
    }

    private var favoriteServers: [HostConfig] {
        viewModel.serversSortedForSwitcher.filter { viewModel.isFavoriteServer($0.id) }
    }

    private func refreshScope(for tab: RootTab) -> AppViewModel.RefreshScope {
        switch tab {
        case .overview:
            return .overview
        case .network:
            return .network
        case .services:
            return .services
        case .docker:
            return .docker
        case .settings:
            return .all
        }
    }
}

private struct InitialSyncOverlay: View {
    @Environment(AppViewModel.self) private var viewModel
    let startDate: Date
    let onRetry: () -> Void
    let onComplete: () -> Void
    private let minimumVisibleDuration: TimeInterval = 5

    @State private var progress: Double = 0.12
    @State private var status = "Connecting to server"
    @State private var hasError = false
    @State private var errorMessage = ""
    @State private var isStalled = false
    @State private var elapsedSeconds: TimeInterval = 0
    @State private var isFinishing = false

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 20) {
                AppIconView(
                    size: 88,
                    cornerRadius: 20,
                    shadowRadius: 10,
                    shadowOffset: CGSize(width: 0, height: 6)
                )

                VStack(spacing: 12) {
                    FancyProgressBar(style: .determinate(progress))
                        .frame(height: 10)

                    Text(status)
                        .font(.headline)
                        .foregroundStyle(DS.textPrimary)
                        .multilineTextAlignment(.center)

                    Text(helperMessage)
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(syncSteps) { step in
                            SyncStepRow(step: step)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .glassCard(padding: 18)

                if hasError {
                    Button("Retry") {
                        resetForRetry()
                        onRetry()
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .frame(maxWidth: 220)
                }
            }
            .padding(.horizontal, DS.screenPadding)
        }
        .ignoresSafeArea()
        .onAppear {
            update(for: viewModel.connectionState)
            updateForLastUpdated(viewModel.lastUpdated)
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.connectionState) { _, newValue in
            update(for: newValue)
        }
        .onChange(of: viewModel.lastUpdated) { _, newValue in
            updateForLastUpdated(newValue)
        }
        .onChange(of: viewModel.lastServicesUpdated) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.pollingService.lastPublicIPUpdated) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.overview) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.network) { _, _ in
            updateProgressFromSignals()
        }
        .task(id: startDate) {
            while !Task.isCancelled && !isFinishing {
                try? await Task.sleep(nanoseconds: 350_000_000)
                elapsedSeconds = Date().timeIntervalSince(startDate)
                if elapsedSeconds > 10, viewModel.lastUpdated == nil, !hasError {
                    isStalled = true
                    status = "Still syncing"
                }
                updateProgressFromSignals()
            }
        }
    }

    private func update(for state: ConnectionState) {
        guard !isFinishing else { return }
        switch state {
        case .connecting:
            setProgress(max(progress, 0.15))
            status = "Connecting to server"
        case .connected:
            setProgress(max(progress, 0.45))
            status = "Fetching metrics"
            hasError = false
        case .error(let message):
            hasError = true
            errorMessage = message
            status = "Connection failed"
        case .disconnected:
            setProgress(max(progress, 0.1))
            status = "Connecting to server"
        }
    }

    private func updateForLastUpdated(_ date: Date?) {
        guard let date, date >= startDate else { return }
        complete()
    }

    private func complete() {
        guard !isFinishing else { return }
        isFinishing = true
        hasError = false
        errorMessage = ""
        status = "Ready"
        setProgress(1.0)
        Task {
            let elapsed = Date().timeIntervalSince(startDate)
            let remaining = max(0, minimumVisibleDuration - elapsed)
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            onComplete()
        }
    }

    private func resetForRetry() {
        hasError = false
        errorMessage = ""
        status = "Connecting to server"
        setProgress(0.12)
        isFinishing = false
        isStalled = false
    }

    private func setProgress(_ value: Double) {
        withAnimation(.snappy(duration: 0.35)) {
            progress = min(1, max(0, value))
        }
    }

    private var helperMessage: String {
        if hasError {
            return errorMessage
        }
        if isStalled {
            return "This is taking longer than usual. Still syncing."
        }
        return "Pulling your first snapshot."
    }

    private func updateProgressFromSignals() {
        guard !hasError else { return }
        let steps = syncSteps
        let completedCount = steps.filter(\.isDone).count
        let total = max(1, steps.count)
        let ratio = Double(completedCount) / Double(total)
        let target = min(0.92, 0.12 + ratio * 0.78)
        setProgress(max(progress, target))

        if let active = steps.first(where: { !$0.isDone }) {
            status = active.status
        } else if !isFinishing {
            status = "Finalizing"
            complete()
        }

        if shouldCompleteAfterMaxWait {
            complete()
        }
    }

    private var syncSteps: [SyncStep] {
        let connected = viewModel.connectionState == .connected
        let hasMetrics = viewModel.overview.uptimeSeconds > 0 || viewModel.overview.memTotalBytes > 0
        let hasDisks = viewModel.overview.rootTotalBytes > 0 || !viewModel.overview.volumes.isEmpty
        let hasNetwork = !viewModel.network.isEmpty
        let servicesReady = viewModel.lastServicesUpdated.map { $0 >= startDate } ?? false
        let publicIPReady = viewModel.pollingService.lastPublicIPUpdated.map { $0 >= startDate } ?? false
        var steps: [SyncStep] = [
            SyncStep(title: "Connecting", status: "Connecting to server", isDone: connected),
            SyncStep(title: "CPU & memory", status: "Pulling CPU & memory", isDone: hasMetrics),
            SyncStep(title: "Disk & mounts", status: "Loading disks & mounts", isDone: hasDisks),
            SyncStep(title: "Network", status: "Loading network interfaces", isDone: hasNetwork),
            SyncStep(title: "Services", status: "Loading services", isDone: servicesReady)
        ]
        if viewModel.hostConfig.publicIPEnabled {
            steps.insert(
                SyncStep(title: "Public IP", status: "Fetching public IP", isDone: publicIPReady),
                at: 4
            )
        }
        return steps
    }

    private var shouldCompleteAfterMaxWait: Bool {
        guard let last = viewModel.lastUpdated, last >= startDate else { return false }
        return elapsedSeconds >= 10
    }
}

private struct SyncStep: Identifiable {
    var id: String { title }
    let title: String
    let status: String
    let isDone: Bool
}

private struct SyncStepRow: View {
    let step: SyncStep

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: step.isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(step.isDone ? DS.success : DS.textTertiary)
                .font(.system(size: 14, weight: .semibold))
            Text(step.title)
                .font(.subheadline)
                .foregroundStyle(step.isDone ? DS.textPrimary : DS.textSecondary)
            Spacer()
        }
    }
}
