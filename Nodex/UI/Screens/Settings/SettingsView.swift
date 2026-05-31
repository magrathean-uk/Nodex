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
    @State private var toolRoute: AppViewModel.SettingsToolRoute?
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

// MARK: - Status Card

extension SettingsView {
    var statusCard: some View {
        Card {
            HStack(spacing: AppSpacing.m) {
                Image(systemName: "server.rack")
                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                    .foregroundStyle(DS.accentPrimary)
                    .frame(width: 32, height: 32)
                    .background(
                        DS.accentPrimary.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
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

                Spacer(minLength: AppSpacing.s)

                connectionStatusBadge
                    .animation(DS.springSnappy, value: settings.connectionState)
            }
            .padding(DS.cardPadding)
            .frame(minHeight: DS.rowMinHeight)
        }
    }

    @ViewBuilder
    var connectionStatusBadge: some View {
        switch settings.connectionState {
        case .connected:
            HStack(spacing: AppSpacing.xs + 2) {
                Text("Live")
                    .font(DS.captionFont)
                    .foregroundStyle(DS.success)
                    .tracking(AppTracking.eyebrow)
                    .textCase(.uppercase)
            }
            .padding(.horizontal, AppSpacing.s + 2)
            .padding(.vertical, AppSpacing.xs + 2)
            .background(
                DS.success.opacity(0.14),
                in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                    .strokeBorder(DS.success.opacity(0.22), lineWidth: 0.75)
            )
        case .connecting:
            Text("Connecting")
                .font(DS.captionFont)
                .foregroundStyle(DS.warning)
                .tracking(AppTracking.eyebrow)
                .textCase(.uppercase)
                .padding(.horizontal, AppSpacing.s + 2)
                .padding(.vertical, AppSpacing.xs + 2)
                .background(
                    DS.warning.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                        .strokeBorder(DS.warning.opacity(0.22), lineWidth: 0.75)
                )
        default:
            if selectedServer != nil {
                Text("Offline")
                    .font(DS.captionFont)
                    .foregroundStyle(DS.textTertiary)
                    .tracking(AppTracking.eyebrow)
                    .textCase(.uppercase)
                    .padding(.horizontal, AppSpacing.s + 2)
                    .padding(.vertical, AppSpacing.xs + 2)
                    .background(
                        DS.textTertiary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                            .strokeBorder(DS.textTertiary.opacity(0.18), lineWidth: 0.75)
                    )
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
            .font(DS.eyebrowFont)
            .foregroundStyle(DS.textTertiary)
            .tracking(AppTracking.eyebrow)
            .padding(.horizontal, DS.screenPadding)
            .padding(.bottom, AppSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
