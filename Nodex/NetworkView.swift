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
        AppShell {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    statusBanner
                    publicIPHeader
                    networkSummaryCard
                    interfacesSection
                }
                .padding(.horizontal, 16)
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
                    color: .semanticYellow,
                    icon: "bolt.horizontal",
                    showProgress: true
                )
            case .error(let message):
                banner(
                    title: "Connection error",
                    subtitle: message,
                    color: .semanticRed,
                    icon: "exclamationmark.triangle.fill",
                    showRetry: !viewModel.isReconnecting,
                    showProgress: viewModel.isReconnecting
                )
            case .connected:
                banner(
                    title: "Live",
                    subtitle: viewModel.isReconnecting ? "Reconnecting..." : "Streaming interface stats",
                    color: viewModel.isReconnecting ? .semanticYellow : .semanticGreen,
                    icon: viewModel.isReconnecting ? "arrow.triangle.2.circlepath" : "dot.radiowaves.left.and.right",
                    showProgress: viewModel.isReconnecting
                )
            }
        }
    }

    func banner(title: String, subtitle: String, color: Color, icon: String, showRetry: Bool = false, showProgress: Bool = false) -> some View {
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppTypography.headline)
                    Text(subtitle)
                        .font(AppTypography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if showProgress {
                    ProgressView()
                        .controlSize(.small)
                } else if showRetry {
                    Button("Retry") {
                        Task { await viewModel.retryConnection() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(color)
                }
            }
        }
    }

    var publicIPHeader: some View {
        GlassCard(padding: 12) {
            HStack {
                Label("Public IP", systemImage: "globe")
                    .font(AppTypography.headline)
                Spacer()
                Text(viewModel.publicIP ?? defaultIP ?? "Waiting…")
                    .font(AppTypography.code)
                    .foregroundStyle(.secondary)
            }
        }
    }

    var defaultIP: String? {
        if let ipv4 = primaryInterface?.ipv4Address { return ipv4 }
        if let ipv6 = primaryInterface?.ipv6Address { return ipv6 }
        return nil
    }
    
    var primaryInterface: NetworkInterface? {
        if let def = viewModel.network.first(where: { $0.isDefaultRoute }) {
            return def
        }
        return viewModel.network.first
    }

    var networkSummaryCard: some View {
        let interfaces = viewModel.network.filter { $0.isUp }
        let totalRx = interfaces.reduce(0.0) { $0 + $1.rxRate }
        let totalTx = interfaces.reduce(0.0) { $0 + $1.txRate }
        
        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Total Throughput")
                            .font(AppTypography.headline)
                        Text("Across active interfaces")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 16) {
                    summaryRateRow(icon: "arrow.down.circle.fill", color: .semanticBlue, label: "RX", value: formatBytesPerSecond(Int64(totalRx)))
                    summaryRateRow(icon: "arrow.up.circle.fill", color: .semanticGreen, label: "TX", value: formatBytesPerSecond(Int64(totalTx)))
                }
            }
        }
    }

    func summaryRateRow(icon: String, color: Color, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(AppTypography.metricNumber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var interfacesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Interfaces")
                    .font(AppTypography.headline)
                Spacer()
                Button {
                    withAnimation {
                        showAdvanced.toggle()
                    }
                } label: {
                    Text(showAdvanced ? "Hide Advanced" : "Show Advanced")
                        .font(AppTypography.caption)
                }
            }
            
            if viewModel.network.isEmpty {
                ContentUnavailableView(
                    "No interfaces",
                    systemImage: "network.slash",
                    description: Text("Waiting for network data")
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(displayInterfaces) { iface in
                        NavigationLink {
                            InterfaceDetail(interface: iface)
                        } label: {
                            NetworkInterfaceRow(interface: iface)
                        }
                        .buttonStyle(.plain)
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
        ZStack {
            AppBackground()
            List {
                Section("Link Status") {
                    LabeledContent("Name", value: interface.name)
                    LabeledContent("Status") {
                        if interface.isUp {
                            Text("Up").foregroundStyle(.green)
                        } else {
                            Text("Down").foregroundStyle(.red)
                        }
                    }
                    LabeledContent("Default Route", value: interface.isDefaultRoute ? "Yes" : "No")
                }
                
                Section("Addresses") {
                    if let ipv4 = interface.ipv4Address {
                        LabeledContent("IPv4") {
                            Text(ipv4).font(.monospaced(.body)())
                        }
                    } else {
                        LabeledContent("IPv4", value: "—")
                    }
                    
                    if let ipv6 = interface.ipv6Address {
                        LabeledContent("IPv6") {
                            Text(ipv6).font(.monospaced(.body)())
                        }
                    } else {
                        LabeledContent("IPv6", value: "—")
                    }
                }
                
                Section("Current Traffic") {
                    LabeledContent("RX Rate", value: formatBytesPerSecond(Int64(interface.rxRate)))
                    LabeledContent("TX Rate", value: formatBytesPerSecond(Int64(interface.txRate)))
                }
                
                Section("Total Traffic") {
                    LabeledContent("Total RX", value: ByteFormatter.bytes(interface.rxBytes))
                    LabeledContent("Total TX", value: ByteFormatter.bytes(interface.txBytes))
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(interface.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NetworkInterfaceRow: View {
    let interface: NetworkInterface

    var body: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(interface.name)
                                .font(AppTypography.headline)
                            
                            if interface.isDefaultRoute {
                                Chip(text: "Default", color: .semanticBlue)
                            }
                            if !interface.isUp {
                                Chip(text: "Down", color: .semanticRed)
                            }
                        }
                        
                        if let ipv4 = interface.ipv4Address {
                            Text(ipv4)
                                .font(AppTypography.code)
                                .foregroundStyle(.secondary)
                        } else if let ipv6 = interface.ipv6Address {
                            Text(ipv6)
                                .font(AppTypography.code)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.5))
                }

                Divider().background(Color.white.opacity(0.1))

                HStack(spacing: 12) {
                    metric(title: "RX", value: formatBytesPerSecond(Int64(interface.rxRate)), icon: "arrow.down.circle.fill", color: .semanticBlue)
                    metric(title: "TX", value: formatBytesPerSecond(Int64(interface.txRate)), icon: "arrow.up.circle.fill", color: .semanticGreen)
                }
            }
        }
    }

    private func metric(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(AppTypography.subheadline.weight(.semibold).monospacedDigit())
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
