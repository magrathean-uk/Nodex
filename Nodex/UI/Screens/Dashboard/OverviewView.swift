//
//  OverviewView.swift
//  Nodex

import NodexCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppViewModel.self) var viewModel
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    var onScroll: (CGFloat) -> Void = { _ in }
    @State var capabilitiesRefreshInProgress = false
    @State var overviewRefreshInProgress = false
    @State var showInstructions = false
    @State var metricsStore = MetricsStore.shared
    @State var fleetFilterSelection: FleetSnapshotFilter = .all

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    serverIdentityHeader
                    connectionHealthStrip
                    sudoSuggestionBanner
                    connectionBanner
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
                .animation(DS.springSnappy, value: viewModel.connectionState)
                .animation(DS.springSnappy, value: viewModel.hasSudoAccess)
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
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: AppSpacing.xxl, height: AppSpacing.xxl)
                    .background(tint.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text(summary.title)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                        .contentTransition(.opacity)
                        .animation(DS.valueChange, value: summary.title)
                    Text(summary.subtitle)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: AppSpacing.s)

                VStack(alignment: .trailing, spacing: AppSpacing.xs) {
                    if let latencyText {
                        Text(latencyText)
                            .font(DS.monoFont)
                            .foregroundStyle(DS.textSecondary)
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: latencyText)
                    }
                    if let updatedText {
                        Text(updatedText)
                            .font(DS.captionFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
            }
            .padding(DS.cardPadding)
        }
        .animation(DS.springSnappy, value: viewModel.connectionState)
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
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
    }

    fileprivate var serverIdentityHeader: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text(viewModel.hostConfig.displayName)
                .font(DS.titleFont)
                .foregroundStyle(DS.textPrimary)

            HStack(spacing: AppSpacing.s) {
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
            HStack(spacing: AppSpacing.xs + 1) {
                Text("Live")
                    .font(DS.captionFont)
            }
            .padding(.horizontal, AppSpacing.s + 2)
            .padding(.vertical, AppSpacing.xs + 1)
            .background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
            )
            .foregroundStyle(DS.textSecondary)
            .overlay(
                RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                    .strokeBorder(DS.textPrimary.opacity(0.12), lineWidth: 0.5)
            )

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
                    color: DS.warning, showProgress: true)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        case .connecting:
            banner(
                systemImage: "bolt.horizontal", title: "Connecting…", color: DS.textSecondary,
                showProgress: true)
                .transition(.move(edge: .top).combined(with: .opacity))
        case .disconnected:
            banner(
                systemImage: "wifi.slash",
                title: "Disconnected",
                color: .secondary,
                showProgress: false,
                action: { Task { await viewModel.connect() } }
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        case .error(let message):
            banner(
                systemImage: "exclamationmark.triangle.fill",
                title: message,
                color: DS.destructive,
                showProgress: viewModel.isReconnecting,
                action: viewModel.isReconnecting
                    ? nil : { Task { await viewModel.retryConnection() } }
            )
            .transition(.move(edge: .top).combined(with: .opacity))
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
}

// MARK: - Footer

extension OverviewView {
    fileprivate var lastUpdatedFooter: some View {
        let freshness = viewModel.overviewFreshnessPresentation()
        return HStack(spacing: AppSpacing.xs + 2) {
            Image(systemName: freshnessIcon(for: freshness.state))
                .font(.system(size: 11, weight: .semibold))
            Text("\(freshness.title) · \(freshness.detail)")
                .font(DS.rowSubtitleFont)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: freshness.detail)
            Spacer()
        }
        .foregroundStyle(freshnessColor(for: freshness.state))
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
