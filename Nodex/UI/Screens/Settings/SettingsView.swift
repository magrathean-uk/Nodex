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
        ScreenScaffold(title: "Settings") {
            VStack(alignment: .leading, spacing: DS.cardSpacingOuter) {
                statusCard

                if settings.isDemoMode {
                    demoModeBanner
                }

                serverSection

                monitoringSection

                toolsSection

                appearanceSection

                subscriptionSection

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
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(draft: ServerDraft.prefilled()) { server, shouldConnect in
                settings.addServer(server)
                if shouldConnect || settings.autoConnect {
                    Task {
                        await settings.connect(assumeConnected: shouldConnect, preservePrefetch: true)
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
            Text("This will remove all servers, credentials, history, and preferences.")
        }
        .task {
            await subscriptionManager.bootstrap()
        }
    }
}

// MARK: - Status Card

extension SettingsView {
    var statusCard: some View {
        Card {
            if let selectedServer {
                CardRow(
                    title: "Selected server",
                    subtitle: selectedServer.hostname,
                    value: selectedServer.displayName,
                    leadingIcon: "server.rack",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        DSChip(
                            text: selectedServerStateLabel,
                            style: selectedServerStateStyle,
                            icon: selectedServerStateIcon
                        )
                    }
                )
            } else {
                CardRow(
                    title: "No server selected",
                    subtitle: "Add a server to start monitoring.",
                    leadingIcon: "server.rack",
                    leadingIconColor: DS.textSecondary
                )
            }

            CardDivider()

            CardRow(
                title: "Subscription",
                value: subscriptionStatusLabel,
                leadingIcon: "creditcard",
                leadingIconColor: DS.textSecondary,
                accessory: {
                    DSChip(
                        text: subscriptionChipLabel,
                        style: subscriptionChipStyle,
                        icon: subscriptionChipIcon
                    )
                }
            )
        }
    }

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
                    .font(.subheadline.weight(.semibold))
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

    var selectedServerStateLabel: String {
        if settings.connectionState == .connected { return "Connected" }
        if settings.selectedServerID != nil { return "Idle" }
        return "Inactive"
    }

    var selectedServerStateStyle: DSChipStyle {
        if settings.connectionState == .connected { return .statusSuccess }
        if settings.selectedServerID != nil { return .statusWarning }
        return .statusNeutral
    }

    var selectedServerStateIcon: String? {
        if settings.connectionState == .connected { return "checkmark.circle.fill" }
        if settings.selectedServerID != nil { return "clock" }
        return "minus.circle.fill"
    }

    var subscriptionStatusLabel: String {
        switch subscriptionManager.status {
        case .active: return "Active"
        case .trial: return "Trial"
        case .inactive:
            if let price = subscriptionManager.product?.displayPrice { return price }
            return "Inactive"
        case .unknown: return "–"
        }
    }

    var subscriptionChipLabel: String {
        switch subscriptionManager.status {
        case .active: return "Live"
        case .trial: return "Trial"
        case .inactive: return "Subscribe"
        case .unknown: return "Loading"
        }
    }

    var subscriptionChipStyle: DSChipStyle {
        switch subscriptionManager.status {
        case .active: return .statusSuccess
        case .trial: return .tagAccent
        case .inactive: return .statusNeutral
        case .unknown: return .statusNeutral
        }
    }

    var subscriptionChipIcon: String? {
        switch subscriptionManager.status {
        case .active: return "checkmark.circle.fill"
        case .trial: return "sparkles"
        case .inactive: return "tag"
        case .unknown: return "hourglass"
        }
    }

    func periodDescription(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .day: return period.value == 1 ? "day" : "\(period.value) days"
        case .week: return period.value == 1 ? "week" : "\(period.value) weeks"
        case .month: return period.value == 1 ? "month" : "\(period.value) months"
        case .year: return period.value == 1 ? "year" : "\(period.value) years"
        @unknown default: return "period"
        }
    }
}

// MARK: - Section Header

extension SettingsView {
    func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.7)
            .padding(.horizontal, DS.screenPadding)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
