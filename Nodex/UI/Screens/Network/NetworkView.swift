//
//  NetworkView.swift
//  Nodex
//

import SwiftUI

struct NetworkView: View {
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        List {
            sudoSuggestionBanner
            statusBanner
            streamingCard
            publicIPCard
            interfacesSection
        }
        .listStyle(.insetGrouped)
        .screenTitle("Network", subtitle: "Live interfaces, public IP, and streaming traffic insight.")
        .animation(DS.springSnappy, value: viewModel.connectionState)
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
    }

    func connectionBanner(title: String, subtitle: String, color: Color, icon: String, showRetry: Bool = false, showProgress: Bool = false) -> some View {
        Card {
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            )
        }
    }

    // MARK: - Live streaming card

    var streamingCard: some View {
        Card {
            Toggle(isOn: Binding(
                get: { viewModel.isNetworkStreaming },
                set: { start in
                    if start {
                        viewModel.startNetworkStreaming()
                    } else {
                        Task { await viewModel.stopNetworkStreaming() }
                    }
                }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text("Live streaming")
                        Text(viewModel.isNetworkStreaming ? "Live network data" : "Showing the last snapshot")
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                    }
                } icon: {
                    Image(systemName: viewModel.isNetworkStreaming ? "waveform.path.ecg" : "play.circle")
                        .symbolEffect(.pulse, isActive: viewModel.isNetworkStreaming)
                }
            }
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
        Card(title: "Interfaces") {
            if viewModel.network.isEmpty {
                EmptyStateCard(
                    icon: "network.slash",
                    title: "No interfaces",
                    subtitle: "Waiting for network data"
                )
            } else {
                ForEach(displayInterfaces) { iface in
                    NavigationLink {
                        InterfaceDetail(interface: iface)
                    } label: {
                        NetworkInterfaceRow(interface: iface)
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
        Card(title: "Link Status") {
            CardRow(title: "Name", value: interface.name)
            CardRow(
                title: "Status",
                accessory: {
                    DSChip(
                        text: interface.isUp ? "Up" : "Down",
                        style: interface.isUp ? .statusSuccess : .statusDanger
                    )
                }
            )
            CardRow(title: "Default Route", value: interface.isDefaultRoute ? "Yes" : "No")
            CardRow(title: "Max Speed", value: interface.displaySpeed)
        }
    }

    private var addressSection: some View {
        Card(title: "Addresses") {
            CardRow(title: "IPv4", value: interface.ipv4Address ?? "—", isMonospaced: true)
            CardRow(title: "IPv6", value: interface.ipv6Address ?? "—", isMonospaced: true)
        }
    }

    private var currentTrafficSection: some View {
        Card(title: "Current Traffic") {
            CardRow(title: "RX Rate", value: formatBytesPerSecond(Int64(interface.rxRate)), isMonospaced: true)
            CardRow(title: "TX Rate", value: formatBytesPerSecond(Int64(interface.txRate)), isMonospaced: true)
        }
    }

    private var totalTrafficSection: some View {
        Card(title: "Total Traffic") {
            CardRow(title: "Total RX", value: ByteFormatter.bytes(interface.rxBytes), isMonospaced: true)
            CardRow(title: "Total TX", value: ByteFormatter.bytes(interface.txBytes), isMonospaced: true)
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
                        .imageScale(.small)
                    Text(ByteFormatter.bitRate(interface.txRate))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: interface.txRate)
                }
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "arrow.down")
                        .imageScale(.small)
                    Text(ByteFormatter.bitRate(interface.rxRate))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: interface.rxRate)
                }
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.textSecondary)
            }
        }
    }
}

private func formatBytesPerSecond(_ value: Int64) -> String {
    ByteFormatter.bytesPerSecond(value)
}
