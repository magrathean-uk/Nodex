//
//  NetworkView.swift
//  Nodex
//

import NodexCore
import SwiftUI

struct NetworkView: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var orderMemo = InputMemo<[InterfaceOrderKey], [String]>()
    /// One owner per open list, so closing one never stops the stream of another window.
    @State private var streamOwner = "list-\(UUID().uuidString)"

    var body: some View {
        List {
            statusBanner
            streamingCard
            publicIPCard
            interfacesSection
        }
        .screenList()
        .monitoringTitle("Network")
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .onAppear { viewModel.networkStreamScreenAppeared(streamOwner) }
        .onDisappear {
            Task { await viewModel.networkStreamScreenDisappeared(streamOwner) }
        }
        .outcomeRefreshable { await viewModel.refreshOrConnect(scope: .network) }
    }
}

/// A rate needs two readings; until the second one there is none, which is not the same as no traffic.
private func networkRateText(_ rate: Double?) -> String {
    rate.map { ByteFormatter.bytesPerSecond($0) } ?? "Waiting"
}

private extension AppViewModel {
    func networkStreamStatus(at now: Date) -> NetworkStreamStatus {
        NetworkStreamPolicy.status(
            isConnected: connectionState == .connected,
            requested: isNetworkStreaming,
            requestedAt: networkStreamRequestedAt,
            lastFrameAt: lastNetworkFrameAt,
            now: now)
    }

    /// Loopback always has an address, so a list without any means that the server gave none, not that its
    /// interfaces have none. The default route comes from the same tool.
    var hasInterfaceAddresses: Bool {
        network.contains { $0.ipv4Address != nil || $0.ipv6Address != nil }
    }
}

private extension NetworkView {
    // MARK: - Connection status banner

    var statusBanner: some View {
        Group {
            switch viewModel.connectionState {
            case .disconnected:
                connectionBanner(
                    title: "Not connected",
                    subtitle: "Connect to this server to see live network data",
                    color: DS.textSecondary,
                    icon: "wifi.slash",
                    showRetry: true,
                    actionTitle: "Connect"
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

    func connectionBanner(title: String, subtitle: String, color: Color, icon: String, showRetry: Bool = false, showProgress: Bool = false, actionTitle: String = "Retry") -> some View {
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
                        Button(actionTitle) {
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
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let status = viewModel.networkStreamStatus(at: context.date)
            Card {
                Toggle(isOn: Binding(
                    get: { status.isOn },
                    set: { start in
                        if start {
                            viewModel.startNetworkStreaming()
                        } else {
                            Task { await viewModel.endNetworkStreaming() }
                        }
                    }
                )) {
                    Label {
                        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                            Text("Live streaming")
                            Text(status.detail)
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                    } icon: {
                        Image(systemName: streamIcon(status.phase))
                            .symbolEffect(.pulse, isActive: status.phase == .starting || status.phase == .receiving)
                    }
                }
                .disabled(!status.isToggleEnabled)
                .animation(DS.springSnappy, value: status.phase)
            }
        }
    }

    func streamIcon(_ phase: NetworkStreamPhase) -> String {
        switch phase {
        case .receiving: return "waveform.path.ecg"
        case .interrupted, .failed: return "exclamationmark.triangle"
        case .starting: return "hourglass"
        case .offline, .off: return "play.circle"
        }
    }

    // MARK: - Public IP card

    var publicIPCard: some View {
        let display = PublicIPPolicy.display(
            enabled: viewModel.hostConfig.publicIPEnabled,
            isConnected: viewModel.connectionState == .connected,
            lookupPaused: Foundation.ProcessInfo.processInfo.isLowPowerModeEnabled,
            record: viewModel.publicIPRecord,
            now: Date())
        return Card {
            CardRow(
                title: "Public IP",
                subtitle: publicIPSubtitle(display),
                value: publicIPValue(display),
                leadingIcon: "network",
                leadingIconColor: DS.textSecondary,
                isMonospaced: publicIPIsResolved(display)
            )
        }
    }

    func publicIPValue(_ display: PublicIPDisplay) -> String {
        switch display {
        case .disabled: return "Disabled"
        case .waiting: return "Waiting"
        case .fetching: return "Fetching…"
        case .unavailable: return "Unavailable"
        case .fresh(let ip), .cached(let ip, _): return ip
        }
    }

    func publicIPSubtitle(_ display: PublicIPDisplay) -> String? {
        switch display {
        case .disabled: return "The lookup asks outside services. Turn it on in Settings."
        case .waiting(let reason): return reason
        case .cached(_, let fetchedAt) where ClockPolicy.isAhead(fetchedAt, of: Date()):
            return "Cached, time of the lookup unknown"
        case .cached(_, let fetchedAt):
            let age = RelativeDateTimeFormatter().localizedString(for: fetchedAt, relativeTo: Date())
            return "Cached, last looked up \(age)"
        case .unavailable: return "The last lookup failed"
        case .fetching, .fresh: return nil
        }
    }

    func publicIPIsResolved(_ display: PublicIPDisplay) -> Bool {
        switch display {
        case .fresh, .cached: return true
        default: return false
        }
    }

    // MARK: - Interfaces section

    var interfacesSection: some View {
        Card(title: "Interfaces") {
            if viewModel.network.isEmpty {
                noInterfaces
            } else {
                ForEach(displayInterfaces) { iface in
                    NavigationLink {
                        InterfaceDetail(serverID: viewModel.hostConfig.id, interfaceName: iface.name)
                    } label: {
                        NetworkInterfaceRow(
                            interface: iface, addressesReported: viewModel.hasInterfaceAddresses)
                    }
                    .accessibilityIdentifier("network.interface")
                }
            }
        }
    }

    /// Only a reading can say that there are none.
    @ViewBuilder
    var noInterfaces: some View {
        if viewModel.lastUpdated != nil {
            EmptyStateCard(
                icon: "network.slash", title: "No interfaces reported",
                subtitle: "The last reading listed no network interface.")
        } else {
            EmptyStateCard(
                icon: "network", title: "Interfaces not read yet",
                subtitle: MonitoringContextPolicy.awaitsReadings(viewModel.monitoringConnectionKind)
                    ? "Waiting for network data" : "Connect to see readings")
        }
    }

    /// The default route first. The order is worked out only when an interface appears, goes or changes
    /// default route; rate-only updates reuse it and just look the live rows up by name.
    var displayInterfaces: [NetworkInterface] {
        let interfaces = viewModel.network
        let keys = interfaces.map { InterfaceOrderKey(name: $0.name, isDefaultRoute: $0.isDefaultRoute) }
        let order = orderMemo.value(for: keys, compute: InterfaceOrderPolicy.orderedNames)
        let byName = Dictionary(interfaces.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byName[$0] }
    }
}

// MARK: - Interface Detail

/// Bound to the server and interface name of the row that opened it, and read from the live list on every
/// update, so it agrees with the row and says so when the interface disappears.
private struct InterfaceDetail: View {
    @Environment(AppViewModel.self) private var viewModel
    let serverID: UUID
    let interfaceName: String
    /// One owner per open detail, as for the list.
    @State private var streamOwner = "interface-\(UUID().uuidString)"

    private var resolution: InterfaceDetailResolution {
        InterfaceDetailResolution.resolve(
            boundServerID: serverID, selectedServerID: viewModel.hostConfig.id,
            boundName: interfaceName, availableNames: viewModel.network.map(\.name))
    }

    var body: some View {
        Group {
            if resolution == .found, let interface = viewModel.network.first(where: { $0.name == interfaceName }) {
                ScreenScaffold {
                    linkStatusSection(interface)
                    addressSection(interface)
                    currentTrafficSection(interface)
                    totalTrafficSection(interface)
                }
            } else {
                ContentUnavailableView(
                    "Interface not available",
                    systemImage: "network.slash",
                    description: Text(
                        resolution == .otherServer
                            ? "This interface belongs to a different server."
                            : "\(interfaceName) is no longer reported by the server."))
            }
        }
        .navigationTitle(interfaceName)
        .navigationTitleDisplayMode(.inline)
        .onAppear { viewModel.networkStreamScreenAppeared(streamOwner) }
        .onDisappear {
            Task { await viewModel.networkStreamScreenDisappeared(streamOwner) }
        }
    }

    private func linkStatusSection(_ interface: NetworkInterface) -> some View {
        Card(title: "Link Status") {
            CardRow(title: "Name", value: interface.name)
            CardRow(
                title: "Status",
                accessory: {
                    DSChip(
                        text: interface.linkState.label,
                        style: linkStyle(interface.linkState)
                    )
                }
            )
            CardRow(title: "Default Route", value: interface.isDefaultRoute ? "Yes" : missingText("No"))
            CardRow(title: "Max Speed", value: interface.displaySpeed)
        }
    }

    private func addressSection(_ interface: NetworkInterface) -> some View {
        Card(title: "Addresses") {
            CardRow(title: "IPv4", value: interface.ipv4Address ?? missingText("None"), isMonospaced: true)
            CardRow(title: "IPv6", value: interface.ipv6Address ?? missingText("None"), isMonospaced: true)
        }
    }

    /// `text` is a fact only when the server reported its addresses.
    private func missingText(_ text: String) -> String {
        viewModel.hasInterfaceAddresses ? text : "Not reported"
    }

    private func currentTrafficSection(_ interface: NetworkInterface) -> some View {
        Card(title: "Current Traffic") {
            CardRow(title: "RX Rate", value: networkRateText(interface.rxRate), isMonospaced: true)
            CardRow(title: "TX Rate", value: networkRateText(interface.txRate), isMonospaced: true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                CardRow(title: "Live streaming", subtitle: viewModel.networkStreamStatus(at: context.date).detail)
            }
        }
    }

    private func linkStyle(_ state: NetworkLinkState) -> DSChipStyle {
        switch state {
        case .up: return .statusSuccess
        case .down: return .statusDanger
        case .unknown, .notReported: return .statusNeutral
        }
    }

    private func totalTrafficSection(_ interface: NetworkInterface) -> some View {
        Card(title: "Total Traffic") {
            CardRow(title: "Total RX", value: ByteFormatter.bytes(interface.rxBytes), isMonospaced: true)
            CardRow(title: "Total TX", value: ByteFormatter.bytes(interface.txBytes), isMonospaced: true)
        }
    }
}

// MARK: - Interface Row

private struct NetworkInterfaceRow: View {
    let interface: NetworkInterface
    let addressesReported: Bool

    private var roleChip: some View {
        Group {
            if interface.name == "lo" {
                Chip(text: "Loopback", color: DS.textTertiary)
            } else if interface.isDefaultRoute {
                Chip(text: "Default", color: DS.textSecondary)
            } else if interface.linkState == .up {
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

                Text(interface.ipv4Address ?? (addressesReported ? "No IPv4" : "IPv4 not reported"))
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
                    Text(networkRateText(interface.txRate))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: interface.txRate)
                }
                .font(DS.rowSubtitleFont.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "arrow.down")
                        .imageScale(.small)
                    Text(networkRateText(interface.rxRate))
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

