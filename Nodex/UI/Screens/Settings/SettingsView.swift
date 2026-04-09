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
        ScreenScaffold(
            title: "Settings",
            subtitle: "Control center for servers, security, and billing."
        ) {
            VStack(alignment: .leading, spacing: DS.cardSpacingOuter) {
                settingsOverviewCard

                VStack(alignment: .leading, spacing: DS.cardSpacingOuter) {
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
            }
        }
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
            await subscriptionManager.bootstrap()
        }
    }
}

// MARK: - Shared Helpers

extension SettingsView {
    func settingsSectionHeader(
        _ title: String,
        subtitle: String? = nil,
        icon: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .frame(width: 18)
                }

                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
                    .tracking(0.7)
            }

            if let subtitle {
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, DS.screenPadding)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var settingsOverviewCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Overview")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.textTertiary)
                        .tracking(0.7)
                        .textCase(.uppercase)

                    Text("One place for servers, security, and billing.")
                        .font(DS.titleFont)
                        .foregroundStyle(DS.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Keep your live connection, subscription, and safety settings in sync.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, DS.cardPadding)
                .padding(.top, DS.cardPadding)
                .padding(.bottom, DS.cardPadding)

                if selectedServer != nil || subscriptionManager.status != .unknown || settings.isDemoMode {
                    CardDivider()
                }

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
                        title: "Selected server",
                        subtitle: "Add a server to start monitoring.",
                        leadingIcon: "server.rack",
                        leadingIconColor: DS.textSecondary
                    )
                }

                if selectedServer != nil || subscriptionManager.status != .unknown || settings.isDemoMode {
                    CardDivider()
                }

                CardRow(
                    title: "Subscription",
                    subtitle: subscriptionOverviewSubtitle,
                    value: subscriptionOverviewValue,
                    leadingIcon: "creditcard",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        DSChip(
                            text: subscriptionOverviewChipLabel,
                            style: subscriptionOverviewChipStyle,
                            icon: subscriptionOverviewChipIcon
                        )
                    }
                )

                if settings.isDemoMode {
                    CardDivider()
                    CardRow(
                        title: "Mode",
                        subtitle: "Demo mode keeps adding servers disabled.",
                        value: "Demo",
                        leadingIcon: "sparkles",
                        leadingIconColor: DS.warning,
                        accessory: {
                            DSChip(text: "Locked", style: .statusWarning, icon: "lock.fill")
                        }
                    )
                }
            }
        }
    }

    var selectedServer: HostConfig? {
        guard let selected = settings.selectedServerID,
            let server = settings.servers.first(where: { $0.id == selected })
        else {
            return nil
        }
        return server
    }

    var selectedServerStateLabel: String {
        if settings.connectionState == .connected {
            return "Connected"
        }
        if settings.selectedServerID != nil {
            return "Idle"
        }
        return "Inactive"
    }

    var selectedServerStateStyle: DSChipStyle {
        if settings.connectionState == .connected {
            return .statusSuccess
        }
        if settings.selectedServerID != nil {
            return .statusWarning
        }
        return .statusNeutral
    }

    var selectedServerStateIcon: String? {
        if settings.connectionState == .connected {
            return "checkmark.circle.fill"
        }
        if settings.selectedServerID != nil {
            return "clock"
        }
        return "minus.circle.fill"
    }

    var subscriptionOverviewValue: String {
        switch subscriptionManager.status {
        case .active:
            return "Active"
        case .trial:
            return "Trial"
        case .inactive:
            return "Subscribe"
        case .unknown:
            return "Loading"
        }
    }

    var subscriptionOverviewSubtitle: String {
        if let product = subscriptionManager.product {
            if let period = product.subscription?.subscriptionPeriod {
                return "\(product.displayPrice) / \(periodDescription(period))"
            }
            return product.displayPrice
        }

        switch subscriptionManager.status {
        case .active(let renewalDate):
            if let renewalDate {
                return "Renews on \(renewalDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)))."
            }
            return "Entitlement is live."
        case .trial(let endDate):
            return "Trial ends \(endDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)))."
        case .inactive:
            return "Store pricing loads from your storefront."
        case .unknown:
            return "Checking App Store pricing and entitlement."
        }
    }

    var subscriptionOverviewChipLabel: String {
        switch subscriptionManager.status {
        case .active:
            return "Live"
        case .trial:
            return "Trial"
        case .inactive:
            return "Store price"
        case .unknown:
            return "Loading"
        }
    }

    var subscriptionOverviewChipStyle: DSChipStyle {
        switch subscriptionManager.status {
        case .active:
            return .statusSuccess
        case .trial:
            return .tagAccent
        case .inactive:
            return .statusNeutral
        case .unknown:
            return .statusNeutral
        }
    }

    var subscriptionOverviewChipIcon: String? {
        switch subscriptionManager.status {
        case .active:
            return "checkmark.circle.fill"
        case .trial:
            return "sparkles"
        case .inactive:
            return "tag"
        case .unknown:
            return "hourglass"
        }
    }

    func periodDescription(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .day:
            return period.value == 1 ? "day" : "\(period.value) days"
        case .week:
            return period.value == 1 ? "week" : "\(period.value) weeks"
        case .month:
            return period.value == 1 ? "month" : "\(period.value) months"
        case .year:
            return period.value == 1 ? "year" : "\(period.value) years"
        @unknown default:
            return "period"
        }
    }
}
