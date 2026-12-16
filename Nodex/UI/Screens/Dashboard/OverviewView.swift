//
//  OverviewView.swift
//  Nodex

import NodexCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppViewModel.self) var viewModel
    @State var capabilitiesRefreshInProgress = false
    @State var overviewRefreshInProgress = false
    @State var showInstructions = false
    @State var metricsStore = MetricsStore.shared
    @State var fleetFilterSelection: FleetSnapshotFilter = .all

    var body: some View {
        List {
            connectionHealthStrip
            sudoSuggestionBanner
            metricsInstructionsSection
            fleetSnapshotSection
            metricsGrid
            storageSection
            AlertsExpandableSection()
            lastUpdatedFooter
        }
        .listStyle(.insetGrouped)
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .animation(DS.springSnappy, value: viewModel.hasSudoAccess)
        .hapticRefreshable {
            if viewModel.connectionState == .connected {
                await viewModel.refreshMetricsNow()
                if !viewModel.capabilitiesReady && !capabilitiesRefreshInProgress {
                    capabilitiesRefreshInProgress = true
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            } else {
                await viewModel.connect()
            }
        }
        .navigationTitle(viewModel.hostConfig.displayName)
        .navigationSubtitle(viewModel.hostConfig.distro.displayName)
        .task {
            await refreshOverviewIfNeeded()
            await refreshCapabilitiesIfNeeded()
        }
        .onChange(of: viewModel.connectionState) { _, newState in
            if newState == .connected && !viewModel.capabilitiesReady
                && !capabilitiesRefreshInProgress
            {
                capabilitiesRefreshInProgress = true
                Task {
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            }
            if newState == .connected {
                Task { await refreshOverviewIfNeeded() }
            }
        }
        .onAppear {
            Task {
                await refreshOverviewIfNeeded()
                await refreshCapabilitiesIfNeeded()
            }
        }
    }
}

// MARK: - Header

extension OverviewView {
    fileprivate var connectionHealthStrip: some View {
        let latencyText = viewModel.lastPingLatency.map { String(format: "%.0f ms", $0 * 1_000) }
        let updatedText = viewModel.lastUpdated.map {
            $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        let summary = connectionSummaryText
        let icon = connectionSummaryIcon
        let tint = connectionSummaryTint

        return Card {
            HStack(spacing: AppSpacing.m) {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(summary.title)
                            .foregroundStyle(DS.textPrimary)
                            .contentTransition(.opacity)
                            .animation(DS.valueChange, value: summary.title)
                        Text(summary.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                        if viewModel.connectionState == .connected, viewModel.isReconnecting {
                            Text("Reconnecting…")
                                .font(.subheadline)
                                .foregroundStyle(DS.warning)
                        }
                    }
                } icon: {
                    Image(systemName: icon)
                        .foregroundStyle(tint)
                }

                Spacer(minLength: AppSpacing.s)

                VStack(alignment: .trailing, spacing: AppSpacing.xxs) {
                    if let latencyText {
                        Text(latencyText)
                            .monospacedDigit()
                            .foregroundStyle(DS.textSecondary)
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: latencyText)
                    }
                    if let updatedText {
                        Text(updatedText)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(DS.textSecondary)
                    }
                    connectionControl
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var connectionSummaryText: (title: String, subtitle: String) {
        switch viewModel.connectionState {
        case .connected:
            return ("Live", "Connected and receiving updates.")
        case .connecting:
            return ("Connecting", "Negotiating SSH session.")
        case .disconnected:
            return ("Offline", "Not connected to selected server.")
        case .error(let message):
            return ("Error", message)
        }
    }

    private var connectionSummaryIcon: String {
        switch viewModel.connectionState {
        case .connected:
            return "checkmark.circle.fill"
        case .connecting:
            return "bolt.horizontal"
        case .disconnected:
            return "wifi.slash"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    private var connectionSummaryTint: Color {
        switch viewModel.connectionState {
        case .connected:
            return DS.success
        case .connecting:
            return DS.warning
        case .disconnected:
            return DS.textSecondary
        case .error:
            return DS.destructive
        }
    }

    @ViewBuilder
    fileprivate var sudoSuggestionBanner: some View {
        if viewModel.connectionState == .connected
            && !viewModel.hasSudoAccess
            && viewModel.hostConfig.username.lowercased() != "root"
        {
            SudoSuggestionBanner {
                viewModel.shouldNavigateToSettings = true
            }
        }
    }

    @ViewBuilder
    private var connectionControl: some View {
        switch viewModel.connectionState {
        case .connected:
            if viewModel.isReconnecting {
                ProgressView().tint(DS.warning)
            }
        case .connecting:
            ProgressView().tint(DS.warning)
        case .disconnected:
            connectButton(tint: DS.accentPrimary) { Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) } }
        case .error:
            if viewModel.isReconnecting {
                ProgressView().tint(DS.destructive)
            } else {
                connectButton(tint: DS.destructive) { Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) } }
            }
        }
    }

    private func connectButton(tint: Color, action: @escaping () -> Void) -> some View {
        Button("Connect", action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(tint)
    }
}

// MARK: - Footer

extension OverviewView {
    fileprivate var lastUpdatedFooter: some View {
        let freshness = viewModel.overviewFreshnessPresentation()
        return Section {
        } footer: {
            Label("\(freshness.title) · \(freshness.detail)", systemImage: freshnessIcon(for: freshness.state))
                .foregroundStyle(freshnessColor(for: freshness.state))
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: freshness.detail)
        }
    }

    fileprivate func freshnessIcon(for state: PollingFreshnessState) -> String {
        switch state {
        case .unavailable:
            return "clock.badge.questionmark"
        case .live:
            return "checkmark.circle.fill"
        case .delayed:
            return "clock.badge.exclamationmark"
        case .stale:
            return "exclamationmark.triangle.fill"
        }
    }

    fileprivate func freshnessColor(for state: PollingFreshnessState) -> Color {
        switch state {
        case .unavailable:
            return DS.textSecondary
        case .live:
            return DS.textSecondary
        case .delayed:
            return DS.warning
        case .stale:
            return DS.destructive
        }
    }
}
