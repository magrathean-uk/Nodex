import NodexCore
import SwiftUI

struct RootTabShell: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var selectedTab: RootTab
    @Binding var isToolbarRefreshing: Bool

    var body: some View {
        mainTabs
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mainTabs: some View {
        let tabs = TabView(selection: $selectedTab) {
            Tab(RootTab.overview.title, systemImage: RootTab.overview.systemImage, value: RootTab.overview) {
                tabRoot(for: .overview) { OverviewView() }
            }
            Tab(RootTab.network.title, systemImage: RootTab.network.systemImage, value: RootTab.network) {
                tabRoot(for: .network) { NetworkView() }
            }
            Tab(RootTab.services.title, systemImage: RootTab.services.systemImage, value: RootTab.services) {
                tabRoot(for: .services) { ServicesView() }
            }
            Tab(RootTab.docker.title, systemImage: RootTab.docker.systemImage, value: RootTab.docker) {
                tabRoot(for: .docker) { DockerView() }
            }
            Tab(RootTab.settings.title, systemImage: RootTab.settings.systemImage, value: RootTab.settings) {
                tabRoot(for: .settings) { SettingsView(viewModel: viewModel) }
            }
        }
        .tint(DS.accentPrimary)
        .animation(DS.springSnappy, value: selectedTab)

        return Group {
            if horizontalSizeClass == .regular {
                tabs.tabViewStyle(.sidebarAdaptable)
            } else {
                tabs
            }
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
                    RootTabToolbar(tab: tab, isRefreshing: $isToolbarRefreshing)
                }
        }
    }
}

/// Refresh and the server switcher share one glass group at the trailing end of every tab's navigation bar.
private struct RootTabToolbar: ToolbarContent {
    @Environment(AppViewModel.self) private var viewModel
    private let ungroupedTitle = "Ungrouped"
    let tab: RootTab
    @Binding var isRefreshing: Bool
    @State private var refreshFeedback = RefreshFeedback.skipped
    @State private var refreshTrigger = 0

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            refreshToolbarButton
            serverSwitcherMenu
        }
    }

    @ViewBuilder
    private var refreshToolbarButton: some View {
        Button {
            guard !isRefreshing else { return }
            isRefreshing = true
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
                isRefreshing = false
            }
        } label: {
            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
        .disabled(isRefreshing)
        .accessibilityLabel("Refresh")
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
                            ? "Remove Current from Favourites" : "Favorite Current Server",
                        systemImage: viewModel.isFavoriteServer(selectedID) ? "star.slash" : "star"
                    )
                }
            }
        } label: {
            Label("Switch Server", systemImage: "server.rack")
        }
        .accessibilityLabel("Switch Server")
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
