import NodexCore
import SwiftUI

struct RootTabShell: View {
    @Environment(AppViewModel.self) private var viewModel
    @Binding var selectedTab: RootTab
    @Binding var refreshes: ScopedBusyTracker<AppViewModel.RefreshScope>

    var body: some View {
        mainTabs
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mainTabs: some View {
        // One structure at every width: the system draws a tab bar when compact and the sidebar when regular, so
        // resizing never rebuilds the tab content or its navigation, search and scroll state.
        TabView(selection: $selectedTab) {
            ForEach(RootTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    tabRoot(for: tab) { tabContent(for: tab) }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }

    @ViewBuilder
    private func tabContent(for tab: RootTab) -> some View {
        switch tab {
        case .overview: OverviewView()
        case .network: NetworkView()
        case .services: ServicesView()
        case .docker: DockerView()
        case .settings: SettingsView(viewModel: viewModel)
        }
    }

    private func tabRoot<Content: View>(
        for tab: RootTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
                // The large title shares the bar row with the toolbar buttons instead of sitting under an empty row.
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    RootTabToolbar(tab: tab, refreshes: $refreshes)
                }
        }
    }
}

/// Refresh and the server switcher share one glass group at the trailing end of every tab's navigation bar.
private struct RootTabToolbar: ToolbarContent {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.appLock) private var appLock
    private let ungroupedTitle = "Ungrouped"
    let tab: RootTab
    @Binding var refreshes: ScopedBusyTracker<AppViewModel.RefreshScope>
    @State private var refreshFeedback = RefreshFeedback.skipped
    @State private var refreshTrigger = 0

    /// Busy only for this tab's scope on the selected server; another tab's refresh never shows here.
    private var isRefreshing: Bool {
        refreshes.isBusy(server: viewModel.selectedServerID, scope: tab.refreshScope)
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            refreshToolbarButton
            serverSwitcherMenu
        }
    }

    @ViewBuilder
    private var refreshToolbarButton: some View {
        Button {
            let serverID = viewModel.selectedServerID
            let scope = tab.refreshScope
            guard refreshes.begin(server: serverID, scope: scope) else { return }
            // Overview holds the Fleet Board, so its refresh asks the other servers too, beside this one.
            if tab == .overview { Task { await viewModel.refreshFleetReadings(userAsked: true) } }
            Task {
                let wasConnected = viewModel.connectionState == .connected
                let before = viewModel.lastUpdated
                if wasConnected {
                    await viewModel.refreshNow(scope: tab.refreshScope)
                } else {
                    await viewModel.connect()
                }
                refreshFeedback = RefreshFeedback.outcome(
                    wasConnected: wasConnected, isConnected: viewModel.connectionState == .connected,
                    updatedBefore: before, updatedAfter: viewModel.lastUpdated)
                refreshTrigger += 1
                refreshes.end(server: serverID, scope: scope)
            }
        } label: {
            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
        .disabled(isRefreshing || appLock.isLocked)
        .accessibilityLabel("Refresh")
        // Command-R refreshes the visible destination only; there is no keyboard route to destructive actions.
        .keyboardShortcut("r", modifiers: .command)
        // Only a refresh that brought a new reading is a success; skipped or failed work says so.
        .sensoryFeedback(trigger: refreshTrigger) { _, _ in
            refreshFeedback == .succeeded ? .success : .warning
        }
    }

    @ViewBuilder
    private var serverSwitcherMenu: some View {
        Menu {
            if !favoriteServers.isEmpty {
                Section("Favourites") {
                    ForEach(favoriteServers) { server in
                        serverSwitchButton(server)
                    }
                }
            }

            ForEach(nonFavoriteServerSections) { section in
                Section(section.title) {
                    ForEach(section.servers) { server in
                        serverSwitchButton(server)
                    }
                }
            }

            if let selectedID = viewModel.selectedServerID {
                Button {
                    viewModel.toggleFavoriteServer(selectedID)
                } label: {
                    Label(
                        viewModel.isFavoriteServer(selectedID)
                            ? "Remove Current from Favourites" : "Add Current to Favourites",
                        systemImage: viewModel.isFavoriteServer(selectedID) ? "star.slash" : "star"
                    )
                }
            }
        } label: {
            ServerSwitcherLabel(serverName: selectedServerTitle)
        }
        .accessibilityLabel("Switch Server")
        .accessibilityValue(selectedServerTitle)
    }

    /// The server the tabs are reading, told apart from others that share its name.
    private var selectedServerTitle: String {
        viewModel.chooserTitle(for: viewModel.hostConfig)
    }

    private func serverSwitchButton(_ server: HostConfig) -> some View {
        Button {
            Task { await viewModel.switchServerAndReconnect(server.id) }
        } label: {
            let title = serverMenuTitle(for: server)
            if server.id == viewModel.selectedServerID {
                Label(title, systemImage: "checkmark.circle.fill")
            } else if viewModel.isFavoriteServer(server.id) {
                Label(title, systemImage: "star.fill")
            } else {
                Label(title, systemImage: "server.rack")
            }
        }
    }

    private var favoriteServers: [HostConfig] {
        viewModel.serversSortedForSwitcher.filter { viewModel.isFavoriteServer($0.id) }
    }

    private var nonFavoriteServerSections: [ServerGroupSection] {
        viewModel.serverSectionsForSwitcher.compactMap { section in
            let servers = section.servers.filter { !viewModel.isFavoriteServer($0.id) }
            guard !servers.isEmpty else { return nil }
            let title = section.title.isEmpty ? ungroupedTitle : section.title
            return ServerGroupSection(title: title, servers: servers)
        }
    }

    private func serverMenuTitle(for server: HostConfig) -> String {
        let name = viewModel.chooserTitle(for: server)
        if let groupName = server.groupName {
            return "\(name) · \(groupName)"
        }
        return name
    }
}
