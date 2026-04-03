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
                    color: DS.accentPrimary,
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
            .background(DS.accentPrimary.opacity(0.15), in: Capsule())
            .foregroundStyle(DS.accentPrimary)
            .overlay(Capsule().strokeBorder(DS.accentPrimary.opacity(0.3), lineWidth: 0.5))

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
                systemImage: "bolt.horizontal", title: "Connecting…", color: DS.accent,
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

    fileprivate func banner(
        systemImage: String, title: String, color: Color, showProgress: Bool = false,
        action: (() -> Void)? = nil
    ) -> some View {
        Card {
            CardRow(
                title: title,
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
