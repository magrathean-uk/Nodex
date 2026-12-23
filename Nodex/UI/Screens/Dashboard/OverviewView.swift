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
    /// Counts the servers opened from the Fleet Board; each one brings the list back to its top.
    @State private var openedFromBoard = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appLock) private var appLock
    @AppStorage(SudoSuggestionPolicy.declinedKey) private var sudoDeclined = ""

    /// Nothing is contacted from the background or behind the App Lock cover.
    private var mayReadFleet: Bool { scenePhase == .active && !appLock.isCovered }

    var body: some View {
        ScrollViewReader { proxy in
            overviewList
                .onChange(of: openedFromBoard) { _, _ in
                    withAnimation(DS.springSnappy) { proxy.scrollTo(Self.topRowID, anchor: .center) }
                }
        }
        .task(id: mayReadFleet) {
            guard mayReadFleet else { return }
            await viewModel.refreshFleetReadings()
        }
    }

    private var overviewList: some View {
        List {
            // Readings come first; setup and fleet detail follow storage and alerts (issue #42).
            ForEach(sections, id: \.self) { section in
                sectionView(section)
            }
        }
        .screenList()
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .animation(DS.springSnappy, value: viewModel.hasSudoAccess)
        .outcomeRefreshable {
            Task { await viewModel.refreshFleetReadings(userAsked: true) }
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
    /// The first row that is always there.
    static let topRowID = "overview.cpu"

    private var sections: [OverviewSection] {
        OverviewLayoutPolicy.order(
            showsConnection: OverviewLayoutPolicy.showsConnection(
                kind: viewModel.monitoringConnectionKind, isReconnecting: viewModel.isReconnecting,
                freshness: viewModel.overviewFreshnessState(now: readingNow)),
            hasException: showsSudoBanner)
    }

    private func openServer(_ id: UUID) {
        openedFromBoard += 1
        Task { await viewModel.switchServerAndReconnect(id) }
    }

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
        case .fleet: FleetBoardSection(openServer: { openServer($0) })
        case .footer: latencyFooter
        }
    }
}

// MARK: - Header

extension OverviewView {
    fileprivate func connectionHealthStrip(now: Date) -> some View {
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

                connectionControl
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
        SudoSuggestionPolicy.shouldShow(
            isConnected: viewModel.connectionState == .connected, hasSudoAccess: viewModel.hasSudoAccess,
            username: viewModel.hostConfig.username, serverID: viewModel.hostConfig.id, declined: sudoDeclined)
    }

    @ViewBuilder
    fileprivate var sudoSuggestionBanner: some View {
        if showsSudoBanner {
            SudoSuggestionBanner(
                serverID: viewModel.hostConfig.id,
                limitedMeasurements: viewModel.capabilityGuidance.restrictedMeasurements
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
    /// The title says how old the readings are; what is left to say is how far away the server is. Latency means
    /// something only on a connection to it.
    @ViewBuilder
    fileprivate var latencyFooter: some View {
        if viewModel.connectionState == .connected, let latency = viewModel.lastPingLatency {
            Section {
            } footer: {
                Label("Latency \(String(format: "%.0f ms", latency * 1_000))", systemImage: "stopwatch")
                    .monospacedDigit()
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
