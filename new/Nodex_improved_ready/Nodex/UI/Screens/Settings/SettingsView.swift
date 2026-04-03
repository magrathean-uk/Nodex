import StoreKit
import SwiftUI

struct SettingsView: View {
    @Environment(\.openURL) var openURL
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @State var settings: SettingsState
    @State var showingOnboarding = false
    @State var editingServer: HostConfig?
    @State var subscriptionErrorMessage = ""
    @State var showSubscriptionError = false
    @State var showDemoModeAlert = false
    @State var showResetConfirmation = false
    @State var showPaywall = false
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("com.nodex.theme") var themeSelection: Int = 0

    init(viewModel: AppViewModel) {
        _settings = State(initialValue: SettingsState(viewModel: viewModel))
    }

    var body: some View {
        ScreenScaffold {
            if let status = activeServerStatus {
                StatusCapsule(
                    title: status.title,
                    subtitle: status.subtitle,
                    icon: "server.rack",
                    statusIcon: status.icon,
                    statusColor: status.color
                )
            }

            serverSection
            connectionSection
            pollingSection
            insightsSection
            securitySection
            appearanceSection
            legalSection
            subscriptionSection
            resetSection
        }
        .navigationTitle("Settings")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .navigationDestination(
            isPresented: Binding(
                get: { editingServer != nil },
                set: { isPresented in
                    if !isPresented {
                        editingServer = nil
                    }
                }
            )
        ) {
            if let server = editingServer {
                ServerDetailView(server: server, settings: settings)
            }
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(draft: ServerDraft.prefilled()) { server, shouldConnect in
                settings.addServer(server)
                if shouldConnect || settings.autoConnect {
                    Task {
                        await settings.connect(
                            assumeConnected: shouldConnect, preservePrefetch: true)
                    }
                }
                showingOnboarding = false
            }
            .presentationDetents([.large])
        }
        .alert("Subscription", isPresented: $showSubscriptionError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(subscriptionErrorMessage)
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
            Text("This will remove all servers, credentials, history, and preferences. The app will start fresh.")
        }
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }
}

// MARK: - Shared Helpers

extension SettingsView {
    func settingsSectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.5)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var activeServerStatus:
        (title: String, subtitle: String, icon: String, color: Color)?
    {
        guard let selected = settings.selectedServerID,
            let server = settings.servers.first(where: { $0.id == selected })
        else {
            return nil
        }
        let isConnected = settings.connectionState == .connected
        let subtitle = isConnected ? "Connected" : "Inactive"
        let icon = isConnected ? "checkmark.circle.fill" : "minus.circle.fill"
        let color = isConnected ? Color.green : Color.gray
        return (server.displayName, subtitle, icon, color)
    }
}
