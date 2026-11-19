import SwiftUI

struct SettingsView: View {
    @Environment(\.openURL) var openURL
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @State var settings: SettingsState
    @State var showingOnboarding = false
    @State var editingServer: HostConfig?
    @State var purchaseErrorMessage = ""
    @State var showPurchaseError = false
    @State var showDemoModeAlert = false
    @State var showResetConfirmation = false
    @State var showPaywall = false
    @State private var toolRoute: AppViewModel.SettingsToolRoute?
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.theme") var themeSelection: Int = 0

    init(viewModel: AppViewModel) {
        _settings = State(initialValue: SettingsState(viewModel: viewModel))
    }

    var body: some View {
        ScreenScaffold(title: "Settings") {
            VStack(alignment: .leading, spacing: DS.cardSpacingOuter) {
                if settings.isDemoMode {
                    demoModeBanner
                }

                serverSection

                monitoringSection

                toolsSection

                appearanceSection

                premiumSection

                aboutSection

                resetSection
            }
        }
        .navigationDestination(
            isPresented: Binding(
                get: { editingServer != nil },
                set: { if !$0 { editingServer = nil } }
            )
        ) {
            if let server = editingServer {
                ServerDetailView(server: server, settings: settings)
            }
        }
        .navigationDestination(item: $toolRoute) { route in
            SettingsToolRouteDestination(route: route, settings: settings)
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(draft: ServerDraft.prefilled()) { result in
                let decision = settings.addServer(result)
                if decision.shouldConnect {
                    Task {
                        await settings.connect(
                            assumeConnected: result.shouldConnect,
                            preservePrefetch: true
                        )
                    }
                }
                showingOnboarding = false
            }
            .presentationDetents([.large])
        }
        .alert("Purchases", isPresented: $showPurchaseError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(purchaseErrorMessage)
        }
        .alert("Demo Mode", isPresented: $showDemoModeAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Adding servers is disabled in demo mode.")
        }
        .alert("Reset App?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) {
                settings.resetAppData()
                hasCompletedOnboarding = false
                showingOnboarding = false
                editingServer = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all servers, credentials, history, and preferences.")
        }
        .task {
            await subscriptionManager.bootstrap()
            consumePendingToolRoute()
        }
        .onChange(of: settings.pendingSettingsToolRoute) { _, _ in
            consumePendingToolRoute()
        }
    }

    private func consumePendingToolRoute() {
        guard let pending = settings.pendingSettingsToolRoute else { return }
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
                action: nil,
                accessory: {
                    Button("Exit") {
                        settings.disableDemoMode()
                        hasCompletedOnboarding = false
                    }
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.destructive)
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

// MARK: - Section Header

extension SettingsView {
    func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(DS.eyebrowFont)
            .foregroundStyle(DS.textTertiary)
            .tracking(AppTracking.eyebrow)
            .padding(.horizontal, DS.screenPadding)
            .padding(.bottom, AppSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
