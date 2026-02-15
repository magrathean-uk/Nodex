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
        ScreenScaffold {
            statusBanner
            streamingIndicator
            publicIPHeader
            interfacesSection
        }
        .navigationTitle("Network")
        .navigationTitleDisplayMode(.inline)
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
    var statusBanner: some View {
        Group {
            switch viewModel.connectionState {
            case .disconnected:
                banner(
                    title: "Not connected",
                    subtitle: "Select a server and tap Connect in Settings",
                    color: .secondary,
                    icon: "wifi.slash",
                    showRetry: true
                )
            case .connecting:
                banner(
                    title: "Connecting…",
                    subtitle: "Negotiating SSH session",
                    color: DS.warning,
                    icon: "bolt.horizontal",
                    showProgress: true
                )
            case .error(let message):
                banner(
                    title: "Connection error",
                    subtitle: message,
                    color: DS.destructive,
                    icon: "exclamationmark.triangle.fill",
                    showRetry: !viewModel.isReconnecting,
                    showProgress: viewModel.isReconnecting
                )
            case .connected:
                banner(
                    title: "Live",
                    subtitle: viewModel.isReconnecting ? "Reconnecting..." : "Streaming interface stats",
                    color: viewModel.isReconnecting ? DS.warning : DS.success,
                    icon: viewModel.isReconnecting ? "arrow.triangle.2.circlepath" : "dot.radiowaves.left.and.right",
                    showProgress: viewModel.isReconnecting
                )
            }
        }
    }

    var streamingIndicator: some View {
        let status = streamingStatus
        return HStack(spacing: 6) {
            Image(systemName: status.icon)
            Text(status.text)
        }
        .font(.footnote)
        .foregroundStyle(status.color)
        .padding(.horizontal, DS.screenPadding)
    }

    func banner(title: String, subtitle: String, color: Color, icon: String, showRetry: Bool = false, showProgress: Bool = false) -> some View {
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
                                Task { await viewModel.retryConnection() }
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

    var publicIPHeader: some View {
        Card {
            CardRow(
                title: "Public IP",
                subtitle: viewModel.hostConfig.publicIPEnabled ? nil : "Disabled in Settings",
                value: publicIPValue,
                leadingIcon: "globe",
                isMonospaced: true
            )
        }
    }

    var publicIPValue: String {
        guard viewModel.hostConfig.publicIPEnabled else { return "Disabled" }
        if let ip = viewModel.publicIP, !ip.isEmpty {
            return ip
        }
        if viewModel.lastPublicIPUpdated == nil {
            return "Fetching…"
        }
        return "Unavailable"
    }

    var interfacesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DSSectionHeader(title: "Interfaces")
                Spacer()
                Button {
                    Task {
                        if viewModel.connectionState == .connected {
                            await viewModel.refreshMetricsNow()
                        } else {
                            await viewModel.connect()
                        }
                    }
                } label: {
                     Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                }
            }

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

    var streamingStatus: (text: String, icon: String, color: Color) {
        switch viewModel.connectionState {
        case .connected:
            if viewModel.isNetworkStreaming {
                return ("Streaming active", "dot.radiowaves.left.and.right", DS.success)
            }
            return ("Streaming paused (off-tab)", "pause.circle", DS.textSecondary)
        case .connecting:
            return ("Streaming paused (connecting)", "pause.circle", DS.textSecondary)
        case .error(_):
            return ("Streaming paused (disconnected)", "pause.circle", DS.textSecondary)
        case .disconnected:
            return ("Streaming paused (disconnected)", "pause.circle", DS.textSecondary)
        }
    }
}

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
        VStack(alignment: .leading, spacing: 8) {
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
        VStack(alignment: .leading, spacing: 8) {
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
        VStack(alignment: .leading, spacing: 8) {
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
        VStack(alignment: .leading, spacing: 8) {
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

private struct NetworkInterfaceRow: View {
    let interface: NetworkInterface

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(interface.name)
                        .font(DS.rowTitleFont.weight(.semibold))

                    if interface.isDefaultRoute {
                        DSChip(text: "Default", style: .tagAccent)
                    }
                    if !interface.isUp {
                        DSChip(text: "Down", style: .statusNeutral)
                    }
                }

                if let ipv4 = interface.ipv4Address {
                    Text(ipv4)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    Text("No IPv4")
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                }
                
                HStack(spacing: 6) {
                    Text(interface.name == "lo" ? "Loopback" : "Adapter")
                    if interface.displaySpeed != "Unknown" {
                        Text("• \(interface.displaySpeed)")
                    }
                }
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10, weight: .bold))
                    Text(ByteFormatter.bitRate(interface.txRate)) // Changed from txBytesPerSec to txRate
                }
                .font(DS.metricValueFont)
                .foregroundStyle(interface.txRate > 1024 ? DS.accent : DS.textSecondary) // Changed from txBytesPerSec to txRate
                
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10, weight: .bold))
                    Text(ByteFormatter.bitRate(interface.rxRate)) // Changed from rxBytesPerSec to rxRate
                }
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(interface.rxRate > 1024 ? DS.textPrimary : DS.textSecondary) // Changed from rxBytesPerSec to rxRate
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }
}

private func formatBytesPerSecond(_ value: Int64) -> String {
    ByteFormatter.bytesPerSecond(value)
}

private func formatBytesTotal(_ value: Int64) -> String {
    ByteFormatter.bytes(value)
}
