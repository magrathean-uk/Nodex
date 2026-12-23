import NodexCore
import SwiftUI

struct SettingsView: View {
    @State var settings: SettingsState
    @State var showingOnboarding = false
    @State var showDemoModeAlert = false
    @State var showResetConfirmation = false
    @State private var toolRoute: AppViewModel.SettingsToolRoute?
    @State private var serverDetailLink: ServerDetailLink?
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.theme") var themeSelection: Int = 0

    init(viewModel: AppViewModel) {
        _settings = State(initialValue: SettingsState(viewModel: viewModel))
    }

    var body: some View {
        // The same two lines as on the monitoring tabs; the tools below act on this server.
        ScreenScaffold(title: "Settings", subtitle: selectedServer?.displayName ?? "") {
            if settings.isDemoMode {
                demoModeBanner
            }
            if let notice = settings.serverEditNotice {
                Card {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DS.warning)
                    Button("Dismiss") { settings.serverEditNotice = nil }
                }
            }
            serverSection
            monitoringSection
            toolsSection
            appearanceSection
            aboutSection
            resetSection
        }
        .navigationDestination(for: ServerDetailRoute.self) { route in
            if let server = settings.servers.first(where: { $0.id == route.serverID }) {
                ServerDetailView(server: server, settings: settings)
            }
        }
        .navigationDestination(item: $serverDetailLink) { link in
            if let server = settings.servers.first(where: { $0.id == link.serverID }) {
                ServerDetailView(server: server, settings: settings)
            }
        }
        .navigationDestination(item: $toolRoute) { route in
            // A Shortcut run again while its tool is open starts the tool anew instead of leaving the old result.
            SettingsToolRouteDestination(route: route, settings: settings)
                .id(route.id)
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(
                onComplete: { result in
                guard let decision = settings.addServer(result) else { return false }
                if decision.shouldConnect {
                    Task {
                        await settings.connect(
                            assumeConnected: result.shouldConnect,
                            preservePrefetch: true
                        )
                    }
                }
                showingOnboarding = false
                return true
            },
                onCancel: { showingOnboarding = false }
            )
            .presentationDetents([.large])
        }
        .alert("Demo Mode", isPresented: $showDemoModeAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Adding servers is disabled in demo mode.")
        }
        .alert("Reset App?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) {
                settings.resetAppData()
                // Servers that could not be deleted stay listed, so the reset can be run again.
                hasCompletedOnboarding = !settings.servers.isEmpty
                showingOnboarding = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all servers, credentials, history, and preferences.")
        }
        .task {
            consumePendingToolRoute()
            consumePendingServerDetail()
        }
        .onChange(of: settings.pendingSettingsToolRoute) { _, _ in
            consumePendingToolRoute()
        }
        .onChange(of: settings.pendingServerDetailID) { _, _ in
            consumePendingServerDetail()
        }
    }

    /// Opens the server the banner named, only while it is still the selected one.
    private func consumePendingServerDetail() {
        guard let pending = settings.pendingServerDetailID else { return }
        settings.pendingServerDetailID = nil
        guard IntentRouteArming.isCurrent(routeServerID: pending, selected: settings.selectedServerID) else { return }
        serverDetailLink = ServerDetailLink(serverID: pending)
    }

    private func consumePendingToolRoute() {
        guard let pending = settings.pendingSettingsToolRoute else { return }
        // A route is armed only once its server is selected. If the selection moved on, it is dropped, never run.
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: settings.selectedServerID) else {
            settings.pendingSettingsToolRoute = nil
            return
        }
        toolRoute = pending
        settings.pendingSettingsToolRoute = nil
    }
}

// MARK: - Demo Mode and Selected Server

extension SettingsView {
    var demoModeBanner: some View {
        Card {
            CardRow(
                title: "Demo Mode",
                subtitle: "Showing simulated data. Adding servers is disabled.",
                leadingIcon: "sparkles",
                leadingIconColor: DS.warning,
                accessory: {
                    Button("Exit", role: .destructive) {
                        settings.disableDemoMode()
                        hasCompletedOnboarding = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            )
        }
    }

    var selectedServer: HostConfig? {
        guard let selected = settings.selectedServerID,
            let server = settings.servers.first(where: { $0.id == selected })
        else { return nil }
        return server
    }

}

/// A pushed server detail, resolved from the saved servers when the row is opened.
struct ServerDetailLink: Hashable, Identifiable {
    let serverID: UUID
    var id: UUID { serverID }
}

struct ServerDetailRoute: Hashable {
    let serverID: UUID
}
