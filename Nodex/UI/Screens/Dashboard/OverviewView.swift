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
    /// Decides which readings are old; `readingClock` moves it.
    @State var readingNow = Date()

    var body: some View {
        List {
            // Readings come first; setup and fleet detail follow storage and alerts (issue #42).
            ForEach(OverviewLayoutPolicy.order(hasException: showsSudoBanner), id: \.self) { section in
                sectionView(section)
            }
        }
        .listStyle(.insetGrouped)
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .animation(DS.springSnappy, value: viewModel.hasSudoAccess)
        .outcomeRefreshable {
            let wasConnected = viewModel.connectionState == .connected
            let before = viewModel.lastUpdated
            if wasConnected {
                await viewModel.refreshMetricsNow()
                if !viewModel.capabilitiesReady && viewModel.capabilityDetectionError == nil
                    && !capabilitiesRefreshInProgress
                {
                    capabilitiesRefreshInProgress = true
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            } else {
                await viewModel.connect()
            }
            return RefreshFeedback.outcome(
                wasConnected: wasConnected, isConnected: viewModel.connectionState == .connected,
                updatedBefore: before, updatedAfter: viewModel.lastUpdated)
        }
        .monitoringTitle(viewModel.hostConfig.displayName)
        .readingClock($readingNow)
        .task {
            await refreshOverviewIfNeeded()
            await refreshCapabilitiesIfNeeded()
        }
        .onChange(of: viewModel.connectionState) { _, newState in
            if newState == .connected && !viewModel.capabilitiesReady
                && viewModel.capabilityDetectionError == nil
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

// MARK: - Section order

extension OverviewView {
    @ViewBuilder
    fileprivate func sectionView(_ section: OverviewSection) -> some View {
        switch section {
        case .connection:
            // A local one-second clock moves the ages and the delayed and stale boundaries; nothing is fetched.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                connectionHealthStrip(now: context.date)
            }
        case .exception: sudoSuggestionBanner
        case .metrics: metricsGrid
        case .trend: trendSection
        case .storage: storageSection
        case .alerts: AlertsExpandableSection()
        case .tools: metricsInstructionsSection
        case .fleet: fleetSnapshotSection
        case .footer:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                lastUpdatedFooter(now: context.date)
            }
        }
    }
}

// MARK: - Header

extension OverviewView {
    fileprivate func connectionHealthStrip(now: Date) -> some View {
        // Latency is only meaningful on a live connection to the selected server.
        let latencyText = viewModel.connectionState == .connected
            ? viewModel.lastPingLatency.map { String(format: "%.0f ms", $0 * 1_000) } : nil
        let updatedText = viewModel.lastUpdated.map {
            $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        let summary = connectionSummaryText(now: now)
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

    private func connectionSummaryText(now: Date) -> (title: String, subtitle: String) {
        let status = MonitoringContextPolicy.statusText(
            kind: viewModel.monitoringConnectionKind,
            lastUpdatedAge: viewModel.lastUpdated.map { max(0, now.timeIntervalSince($0)) },
            expectedInterval: viewModel.configuredPollInterval,
            retryRemaining: MonitoringContextPolicy.retryRemaining(deadline: viewModel.reconnectDeadline, now: now)
        )
        return (status.title, status.detail)
    }

    private var connectionSummaryIcon: String {
        switch viewModel.connectionState {
        case .connected:
            return freshnessIcon(for: viewModel.overviewFreshnessState())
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
            return freshnessColor(for: viewModel.overviewFreshnessState(), live: DS.success)
        case .connecting:
            return DS.warning
        case .disconnected:
            return DS.textSecondary
        case .error:
            return DS.destructive
        }
    }

    fileprivate var showsSudoBanner: Bool {
        viewModel.connectionState == .connected
            && !viewModel.hasSudoAccess
            && viewModel.hostConfig.username.lowercased() != "root"
    }

    @ViewBuilder
    fileprivate var sudoSuggestionBanner: some View {
        if showsSudoBanner {
            SudoSuggestionBanner(
                limitedMeasurements: viewModel.capabilityGuidance.restrictedMeasurements,
                isPasswordMissing: viewModel.isSavedSudoPasswordMissing
            ) {
                viewModel.openSelectedServerSettings()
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
    fileprivate func lastUpdatedFooter(now: Date) -> some View {
        let freshness = viewModel.overviewFreshnessPresentation(now: now)
        let connected = viewModel.connectionState == .connected
        return Section {
        } footer: {
            if connected {
                Label("\(freshness.title) · \(freshness.detail)", systemImage: freshnessIcon(for: freshness.state))
                    .foregroundStyle(freshnessColor(for: freshness.state))
            } else if let last = viewModel.lastUpdated {
                // Not connected: the reading is a dated, saved one, never "Live".
                let age = PollingFreshnessPresentationPolicy.ageDescription(lastUpdatedAge: max(0, now.timeIntervalSince(last)))
                Label("Last successful reading \(age)", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(DS.textSecondary)
            } else {
                Label("No successful reading yet.", systemImage: "clock.badge.questionmark")
                    .foregroundStyle(DS.textSecondary)
            }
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

    fileprivate func freshnessColor(for state: PollingFreshnessState, live: Color = DS.textSecondary) -> Color {
        switch state {
        case .unavailable:
            return DS.textSecondary
        case .live:
            return live
        case .delayed:
            return DS.warning
        case .stale:
            return DS.destructive
        }
    }
}
