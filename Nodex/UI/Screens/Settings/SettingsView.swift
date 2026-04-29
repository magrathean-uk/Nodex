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
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    if let server = selectedServer {
                        Text(server.displayName)
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                            .lineLimit(1)
                        Text(server.hostname)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text("No server selected")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                    }
                }

                Spacer(minLength: 8)

                connectionStatusBadge
            }
            .padding(DS.cardPadding)
            .frame(minHeight: DS.rowMinHeight)
        }
    }

    @ViewBuilder
    var connectionStatusBadge: some View {
        switch settings.connectionState {
        case .connected:
            HStack(spacing: 5) {
                LiveIndicator()
                Text("Live")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        case .connecting:
            Text("Connecting")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
        default:
            if selectedServer != nil {
                Text("Offline")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
            }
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
        Text(title)
            .font(DS.rowSubtitleFont)
            .foregroundStyle(DS.textTertiary)
            .padding(.horizontal, DS.screenPadding)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
