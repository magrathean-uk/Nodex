//
//  OverviewView.swift
//  Nodex

import SwiftUI

struct OverviewView: View {
    @Environment(AppViewModel.self) var viewModel
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    var onScroll: (CGFloat) -> Void = { _ in }
    @State var capabilitiesRefreshInProgress = false
    @State var showInstructions = false
    @State var metricsStore = MetricsStore.shared

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    serverIdentityHeader
                    connectionHealthStrip
                    sudoSuggestionBanner
                    connectionBanner
                    freshnessBanner
                    metricsInstructionsSection
                    fleetSnapshotSection
                    metricsGrid
                    storageSection
                    AlertsExpandableSection()
                    lastUpdatedFooter
                }
                .padding(.horizontal, DS.screenPadding)
                .padding(.top, DS.screenPadding)
                .padding(.bottom, DS.bottomContentInset + DS.screenPadding)
                .contentColumn()
            }
            .coordinateSpace(name: "overviewScroll")
            .onScrollOffset(in: "overviewScroll", perform: onScroll)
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
        }
        .navigationTitle("")
        .navigationTitleDisplayMode(.inline)
        .task { await refreshCapabilitiesIfNeeded() }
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
        }
        .onAppear {
            Task { await refreshCapabilitiesIfNeeded() }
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
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .background(tint.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.title)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text(summary.subtitle)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    if let latencyText {
                        Text(latencyText)
                            .font(DS.monoFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    if let updatedText {
                        Text(updatedText)
                            .font(.caption)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
            }
            .padding(DS.cardPadding)
        }
    }

    private var connectionSummaryText: (title: String, subtitle: String) {
        switch viewModel.connectionState {
        case .connected:
            if viewModel.overviewFreshnessState() == .stale {
                return ("Stale", "Connection up, data needs refresh.")
            }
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
            return viewModel.overviewFreshnessState() == .stale ? "clock.badge.exclamationmark" : "checkmark.circle.fill"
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
            return viewModel.overviewFreshnessState() == .stale ? DS.warning : DS.success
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

    fileprivate var serverIdentityHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(viewModel.hostConfig.displayName)
                .font(.title2.weight(.bold))
                .foregroundStyle(DS.textPrimary)

            HStack(spacing: 8) {
                Chip(
                    text: viewModel.hostConfig.distro.displayName,
                    color: DS.textSecondary,
                    icon: "desktopcomputer"
                )

                liveStatusChip
            }
        }
    }

    @ViewBuilder
    fileprivate var liveStatusChip: some View {
        switch viewModel.connectionState {
        case .connected:
            HStack(spacing: 5) {
                LiveIndicator()
                Text("Live")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .foregroundStyle(DS.textSecondary)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))

        case .connecting:
            Chip(text: "Connecting", color: DS.warning, icon: "bolt.horizontal")

        default:
            Chip(text: "Offline", color: DS.textSecondary)
        }
    }
}

// MARK: - Connection Banner

extension OverviewView {
    @ViewBuilder
    fileprivate var connectionBanner: some View {
        switch viewModel.connectionState {
        case .connected:
            if viewModel.isReconnecting {
                banner(
                    systemImage: "arrow.triangle.2.circlepath", title: "Reconnecting...",
                    color: .orange, showProgress: true)
            }
        case .connecting:
            banner(
                systemImage: "bolt.horizontal", title: "Connecting…", color: DS.textSecondary,
                showProgress: true)
        case .disconnected:
            banner(
                systemImage: "wifi.slash",
                title: "Disconnected",
                color: .secondary,
                showProgress: false,
                action: { Task { await viewModel.connect() } }
            )
        case .error(let message):
            banner(
                systemImage: "exclamationmark.triangle.fill",
                title: message,
                color: DS.destructive,
                showProgress: viewModel.isReconnecting,
                action: viewModel.isReconnecting
                    ? nil : { Task { await viewModel.retryConnection() } }
            )
        }
    }

    @ViewBuilder
    fileprivate var freshnessBanner: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            if viewModel.connectionState == .connected,
                viewModel.overviewFreshnessState(now: context.date) == .stale
            {
                banner(
                    systemImage: "clock.badge.exclamationmark",
                    title: "Data is stale",
                    subtitle: freshnessSubtitle(now: context.date),
                    color: DS.warning,
                    action: { Task { await viewModel.refreshMetricsNow() } }
                )
            }
        }
    }

    fileprivate func banner(
        systemImage: String, title: String, subtitle: String? = nil, color: Color,
        showProgress: Bool = false,
        action: (() -> Void)? = nil
    ) -> some View {
        Card {
            CardRow(
                title: title,
                subtitle: subtitle,
                leadingIcon: systemImage,
                leadingIconColor: color,
                accessory: {
                    if showProgress {
                        ProgressView()
                            .tint(color)
                            .scaleEffect(0.8)
                    } else if let action {
                        Button("Connect", action: action)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(color)
                    }
                }
            )
        }
        .overlay {
            if color == DS.destructive {
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .strokeBorder(DS.destructive.opacity(0.3), lineWidth: 1)
            }
        }
    }

    fileprivate func freshnessSubtitle(now: Date) -> String {
        guard let lastUpdated = viewModel.lastUpdated else {
            return "Waiting for the next snapshot."
        }

        let age = max(0, now.timeIntervalSince(lastUpdated))
        if age < 60 {
            return "Last update \(Int(age))s ago. Pull to refresh."
        }

        let minutes = Int(age / 60)
        if minutes < 60 {
            return "Last update \(minutes)m ago. Pull to refresh."
        }

        let hours = minutes / 60
        if hours < 24 {
            return "Last update \(hours)h ago. Pull to refresh."
        }

        let days = hours / 24
        return "Last update \(days)d ago. Pull to refresh."
    }
}

// MARK: - Footer

extension OverviewView {
    fileprivate var lastUpdatedFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .semibold))
            Text("Updated: \(lastUpdatedText)")
                .font(DS.rowSubtitleFont)
            Spacer()
        }
        .foregroundStyle(DS.textSecondary)
    }

    fileprivate var lastUpdatedText: String {
        guard let date = viewModel.lastUpdated else { return "--" }
        return date.formatted(
            .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }
}
