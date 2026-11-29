//
//  NetworkView.swift
//  Nodex
//

import SwiftUI

struct NetworkView: View {
    @Environment(AppViewModel.self) private var viewModel
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: DS.sectionSpacing) {
                networkHero

                sudoSuggestionBanner
                statusBanner
                streamingCard
                publicIPCard
                interfacesSection
            }
            .contentColumn()
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, DS.screenPadding)
            .padding(.bottom, DS.sectionSpacing)
        }
        .background(AppBackground().ignoresSafeArea())
        .coordinateSpace(name: "networkScroll")
        .onScrollOffset(in: "networkScroll", perform: onScroll)
        .hapticRefreshable {
            if viewModel.connectionState == .connected {
                await viewModel.refreshMetricsNow()
            } else {
                await viewModel.connect()
            }
        }
    }
}

private extension NetworkView {
    var networkHero: some View {
        ScreenHeroHeader(
            title: "Network",
            subtitle: "Live interfaces, public IP, and streaming traffic insight."
        ) {
            DSChip(
                text: viewModel.isNetworkStreaming ? "Streaming" : "Snapshot",
                style: viewModel.isNetworkStreaming ? .statusSuccess : .statusNeutral,
                icon: viewModel.isNetworkStreaming ? "waveform.path.ecg" : "network"
            )
        }
    }

    // MARK: - Sudo Suggestion Banner

    @ViewBuilder
    var sudoSuggestionBanner: some View {
        if viewModel.connectionState == .connected
            && !viewModel.hasSudoAccess
            && viewModel.hostConfig.username.lowercased() != "root"
        {
            SudoSuggestionBanner {
                viewModel.shouldNavigateToSettings = true
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    // MARK: - Connection status banner

    var statusBanner: some View {
        Group {
            switch viewModel.connectionState {
            case .disconnected:
                connectionBanner(
                    title: "Not connected",
                    subtitle: "Select a server and tap Connect in Settings",
                    color: DS.textSecondary,
                    icon: "wifi.slash",
                    showRetry: true
                )
            case .connecting:
                connectionBanner(
                    title: "Connecting…",
                    subtitle: "Negotiating SSH session",
                    color: DS.warning,
                    icon: "bolt.horizontal",
                    showProgress: true
                )
            case .error(let message):
                connectionBanner(
                    title: "Connection error",
                    subtitle: message,
                    color: DS.destructive,
                    icon: "exclamationmark.triangle.fill",
                    showRetry: !viewModel.isReconnecting,
                    showProgress: viewModel.isReconnecting
                )
            case .connected:
                EmptyView()
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
        .animation(DS.springSnappy, value: viewModel.connectionState)
    }

    func connectionBanner(title: String, subtitle: String, color: Color, icon: String, showRetry: Bool = false, showProgress: Bool = false) -> some View {
        Card {
            VStack(spacing: 0) {
                CardRow(
                    title: title,
                    subtitle: subtitle,
                    leadingIcon: icon,
                    leadingIconColor: color,
                    accessory: {
                        if showProgress {
                            ProgressView().controlSize(.small)
                        } else if showRetry {
                            Button("Retry") {
                                Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(color)
                        }
                    }
                )
            }
        }
    }

    // MARK: - Live streaming card

    var streamingCard: some View {
        Card {
            HStack(spacing: AppSpacing.m) {
                if viewModel.isNetworkStreaming {
                    LiveIndicator()
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text("Streaming")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Text("Live network data")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    Spacer()
                    Button("Stop") {
                        Task { await viewModel.stopNetworkStreaming() }
                    }
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                } else {
                    Image(systemName: "play.circle")
                        .font(.system(size: DS.leadingIconSize, weight: .medium))
                        .foregroundStyle(DS.textSecondary)
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text("Start streaming")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Text("Tap to stream live interface data")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                    Spacer()
                    Button("Start") {
                        viewModel.startNetworkStreaming()
                    }
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textSecondary)
                }
            }
            .padding(.horizontal, DS.cardPadding)
            .padding(.vertical, AppSpacing.l)
            .animation(DS.springSnappy, value: viewModel.isNetworkStreaming)
        }
    }

    // MARK: - Public IP card

    var publicIPCard: some View {
        Card {
            CardRow(
                title: "Public IP",
                value: publicIPValue,
                leadingIcon: "network",
                leadingIconColor: DS.textSecondary,
                isMonospaced: publicIPIsResolved
            )
        }
    }

    var publicIPValue: String {
        guard viewModel.hostConfig.publicIPEnabled else { return "Disabled" }
        if let ip = viewModel.publicIP, !ip.isEmpty { return ip }
        if viewModel.pollingService.lastPublicIPUpdated == nil { return "Fetching…" }
        return "Unavailable"
    }

    var publicIPIsResolved: Bool {
        guard viewModel.hostConfig.publicIPEnabled,
              let ip = viewModel.publicIP, !ip.isEmpty else { return false }
        return true
    }

    // MARK: - Interfaces section

    var interfacesSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Interfaces")

            if viewModel.network.isEmpty {
                EmptyStateCard(
                    icon: "network.slash",
                    title: "No interfaces",
                    subtitle: "Waiting for network data"
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(displayInterfaces) { iface in
                            NavigationLink {
                                InterfaceDetail(interface: iface)
                            } label: {
                                NetworkInterfaceRow(interface: iface)
                            }
                            .buttonStyle(.plain)

                            if iface.id != displayInterfaces.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    var displayInterfaces: [NetworkInterface] {
        viewModel.network.sorted { $0.isDefaultRoute && !$1.isDefaultRoute }
    }
}

// MARK: - Interface Detail

private struct InterfaceDetail: View {
    let interface: NetworkInterface

    var body: some View {
        ScreenScaffold {
            linkStatusSection
            addressSection
            currentTrafficSection
            totalTrafficSection
        }
        .navigationTitle(interface.name)
        .navigationTitleDisplayMode(.inline)
    }

    private var linkStatusSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Link Status")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "Name", value: interface.name)
                    CardDivider()
                    CardRow(
                        title: "Status",
                        accessory: {
                            DSChip(
                                text: interface.isUp ? "Up" : "Down",
                                style: interface.isUp ? .statusSuccess : .statusDanger
                            )
                        }
                    )
                    CardDivider()
                    CardRow(title: "Default Route", value: interface.isDefaultRoute ? "Yes" : "No")
                    CardDivider()
                    CardRow(title: "Max Speed", value: interface.displaySpeed)
                }
            }
        }
    }

    private var addressSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Addresses")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "IPv4", value: interface.ipv4Address ?? "—", isMonospaced: true)
                    CardDivider()
                    CardRow(title: "IPv6", value: interface.ipv6Address ?? "—", isMonospaced: true)
                }
            }
        }
    }

    private var currentTrafficSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Current Traffic")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "RX Rate", value: formatBytesPerSecond(Int64(interface.rxRate)), isMonospaced: true)
                    CardDivider()
                    CardRow(title: "TX Rate", value: formatBytesPerSecond(Int64(interface.txRate)), isMonospaced: true)
                }
            }
        }
    }

    private var totalTrafficSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Total Traffic")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "Total RX", value: ByteFormatter.bytes(interface.rxBytes), isMonospaced: true)
                    CardDivider()
                    CardRow(title: "Total TX", value: ByteFormatter.bytes(interface.txBytes), isMonospaced: true)
                }
            }
        }
    }
}

// MARK: - Interface Row

private struct NetworkInterfaceRow: View {
    let interface: NetworkInterface

    private var roleChip: some View {
        Group {
            if interface.name == "lo" {
                Chip(text: "Loopback", color: DS.textTertiary)
            } else if interface.isDefaultRoute {
                Chip(text: "Default", color: DS.textSecondary)
            } else if interface.isUp {
                Chip(text: "Active", color: DS.textSecondary)
            }
        }
    }

    private var interfaceType: String {
        if interface.name == "lo" { return "Loopback" }
        if interface.displaySpeed != "Unknown" { return "Adapter • \(interface.displaySpeed)" }
        return "Adapter"
    }

    var body: some View {
        HStack(spacing: AppSpacing.m) {
            VStack(alignment: .leading, spacing: AppSpacing.xxs + 1) {
                HStack(spacing: AppSpacing.xs + 2) {
                    Text(interface.name)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    roleChip
                }

                Text(interface.ipv4Address ?? "No IPv4")
                    .font(DS.rowSubtitleFont.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)

                Text(interfaceType)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textTertiary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: AppSpacing.xxs + 1) {
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 9, weight: .bold))
                    Text(ByteFormatter.bitRate(interface.txRate))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: interface.txRate)
                }
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 9, weight: .bold))
                    Text(ByteFormatter.bitRate(interface.rxRate))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: interface.rxRate)
                }
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .frame(minHeight: DS.rowMinHeight)
        .contentShape(Rectangle())
    }
}

private func formatBytesPerSecond(_ value: Int64) -> String {
    ByteFormatter.bytesPerSecond(value)
}
