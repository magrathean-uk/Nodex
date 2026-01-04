//
//  NetworkView.swift
//  Nodex
//

import SwiftUI

struct NetworkView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var showAdvanced = false

    var body: some View {
        ScreenScaffold {
            statusBanner
            publicIPHeader
            networkSummaryCard
            interfacesSection
        }
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
        .coordinateSpace(name: "networkScroll")
        .onScrollOffset(in: "networkScroll", perform: onScroll)
        .hapticRefreshable {
            await viewModel.connect()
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
                value: viewModel.publicIP ?? "Fetching…",
                leadingIcon: "globe",
                isMonospaced: true
            )
        }
    }

    var networkSummaryCard: some View {
        let interfaces = viewModel.network.filter { $0.isUp }
        let totalRx = interfaces.reduce(0.0) { $0 + $1.rxRate }
        let totalTx = interfaces.reduce(0.0) { $0 + $1.txRate }
        
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Total Throughput")
                    .font(DS.rowTitleFont.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                    .padding(.horizontal, DS.cardPadding)
                    .padding(.top, DS.cardPadding)
                Text("Across active interfaces")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .padding(.horizontal, DS.cardPadding)

                HStack(spacing: 16) {
                    summaryRateRow(icon: "arrow.down.circle.fill", color: DS.accent, label: "RX", value: formatBytesPerSecond(Int64(totalRx)))
                    summaryRateRow(icon: "arrow.up.circle.fill", color: DS.success, label: "TX", value: formatBytesPerSecond(Int64(totalTx)))
                }
                .padding([.horizontal, .bottom], DS.cardPadding)
            }
        }
    }

    func summaryRateRow(icon: String, color: Color, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
                Text(value)
                    .font(DS.metricValueFont)
                    .foregroundStyle(DS.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var interfacesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DSSectionHeader(title: "Interfaces")
                Spacer()
                Button {
                    showAdvanced.toggle()
                } label: {
                    Text(showAdvanced ? "Hide Advanced" : "Show Advanced")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.accent)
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
        let sorted = viewModel.network.sorted { $0.isDefaultRoute && !$1.isDefaultRoute }
        if showAdvanced {
            return sorted
        }
        return sorted.filter { !isAdvancedInterface($0) }
    }
    
    func isAdvancedInterface(_ interface: NetworkInterface) -> Bool {
        let name = interface.name.lowercased()
        if name == "lo" { return true }
        if name.starts(with: "docker") { return true }
        if name.starts(with: "br-") { return true }
        if name.starts(with: "veth") { return true }
        if name.starts(with: "cni") { return true }
        if name.starts(with: "flannel") { return true }
        return false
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
        .navigationBarTitleDisplayMode(.inline)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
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
                    } else if let ipv6 = interface.ipv6Address {
                        Text(ipv6)
                            .font(DS.codeFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
            }

            HStack(spacing: 12) {
                metric(title: "RX", value: formatBytesPerSecond(Int64(interface.rxRate)), icon: "arrow.down.circle.fill", color: DS.accent)
                metric(title: "TX", value: formatBytesPerSecond(Int64(interface.txRate)), icon: "arrow.up.circle.fill", color: DS.success)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }

    private func metric(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
                Text(value)
                    .font(DS.metricValueFont)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func formatBytesPerSecond(_ value: Int64) -> String {
    ByteFormatter.bytesPerSecond(value)
}

private func formatBytesTotal(_ value: Int64) -> String {
    ByteFormatter.bytes(value)
}
