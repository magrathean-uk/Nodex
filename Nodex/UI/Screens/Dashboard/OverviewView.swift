//
//  OverviewView.swift
//  Nodex
//

import SwiftUI

struct OverviewView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var processSort: ProcessSort = .cpu
    @State private var capabilitiesRefreshInProgress = false
    @State private var showInstructions = false
    @State private var metricsStore = MetricsStore.shared

    var body: some View {
        ScreenScaffold {
            headerSection
            metricsInstructionsSection
            connectionBanner
            fleetSnapshotSection
            metricsGrid
            trafficAndDiskSection
            processSection
            lastUpdatedFooter
        }
        .coordinateSpace(name: "overviewScroll")
        .onScrollOffset(in: "overviewScroll", perform: onScroll)
        .hapticRefreshable {
            if viewModel.connectionState == .connected {
                await viewModel.refreshMetricsNow()
                await refreshProcessesIfPossible()
                if !viewModel.capabilitiesReady && !capabilitiesRefreshInProgress {
                    capabilitiesRefreshInProgress = true
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            } else {
                await viewModel.connect()
            }
        }
        .navigationTitle(viewModel.hostConfig.displayName)
        .navigationTitleDisplayMode(.inline)
        .task { await refreshProcessesIfPossible() }
        .onChange(of: viewModel.connectionState) { old, newState in
            Task { await refreshProcessesIfPossible() }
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
            if viewModel.connectionState == .connected,
                !viewModel.capabilitiesReady,
                !capabilitiesRefreshInProgress
            {
                capabilitiesRefreshInProgress = true
                Task {
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            }
        }
    }
}

extension OverviewView {
    fileprivate var headerSection: some View {
        HStack(spacing: 8) {
            DSChip(
                text: viewModel.hostConfig.distro.displayName, style: .tagAccent,
                icon: "desktopcomputer")
            DSChip(text: connectionLabel, style: connectionChipStyle, icon: connectionIcon)
        }
        .padding(.vertical, 4)  // Reduced vertical padding
    }

    fileprivate var metricsInstructionsSection: some View {
        if viewModel.connectionState != .connected {
            let subtitle: String
            switch viewModel.connectionState {
            case .connecting:
                subtitle = "Checking once connected"
            case .error(let message):
                subtitle = message
            default:
                subtitle = "Connect to detect installed utilities"
            }
            return AnyView(
                Card {
                    CardRow(
                        title: "Enhanced tools",
                        subtitle: subtitle,
                        leadingIcon: "bolt.horizontal",
                        leadingIconColor: DS.accent
                    )
                }
            )
        }

        let missing = missingPackages()
        if viewModel.capabilitiesReady && missing.isEmpty {
            return AnyView(
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardRow(
                            title: "Enhanced tools installed",
                            subtitle: "Detected on this server",
                            leadingIcon: "checkmark.circle.fill",
                            leadingIconColor: DS.success,
                            action: { showInstructions.toggle() },
                            accessory: {
                                Image(systemName: showInstructions ? "chevron.up" : "chevron.down")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.textSecondary)
                            }
                        )
                        if showInstructions {
                            CardDivider()
                            VStack(alignment: .leading, spacing: 8) {
                                Text(
                                    "These are standard system utilities already present on your server. Nodex doesn't install anything; it only reads their output to show extra metrics."
                                )
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                                Text("Examples: sysstat, lm-sensors, ethtool.")
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(DS.textSecondary)
                            }
                            .padding(.horizontal, DS.cardPadding)
                            .padding(.bottom, DS.cardPadding)
                        }
                    }
                }
            )
        }

        return AnyView(
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardRow(
                        title: "Unlock More Metrics",
                        subtitle: "Install standard tools to see temperature & health",
                        action: { showInstructions.toggle() },
                        accessory: {
                            Image(systemName: showInstructions ? "chevron.up" : "chevron.down")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textSecondary)
                        }
                    )
                    if showInstructions {
                        CardDivider()
                        ToolsChecklistView(capabilities: viewModel.capabilities)
                        CardDivider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Run on your server to install missing:")
                                .font(DS.rowSubtitleFont.weight(.semibold))
                                .foregroundStyle(DS.textSecondary)
                            HStack {
                                Text(installCommand(for: missing))
                                    .font(DS.codeFont)
                                    .lineLimit(1)
                                    .foregroundStyle(DS.textSecondary)
                                    .textSelection(.enabled)
                                Spacer()
                                ShareLink(item: installCommand(for: missing)) {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .simultaneousGesture(
                                    TapGesture().onEnded {
                                        viewModel.triggerHaptic(.selection)
                                    })
                            }
                            .padding(10)
                            .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 10))

                            Button {
                                capabilitiesRefreshInProgress = true
                                Task {
                                    await viewModel.refreshCapabilities()
                                    capabilitiesRefreshInProgress = false
                                }
                            } label: {
                                if capabilitiesRefreshInProgress {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Refresh detection", systemImage: "arrow.clockwise")
                                        .font(DS.rowSubtitleFont.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, DS.cardPadding)
                        .padding(.bottom, DS.cardPadding)
                    }
                }
            }
            .padding(.vertical, 4)  // Tighten vertical space around banner
            .padding(.horizontal, DS.cardPadding)  // Ensure banner aligns
        )
    }

    fileprivate func installCommand(for packages: [String]) -> String {
        let pkgs =
            packages.isEmpty
            ? "sysstat lm-sensors ethtool" : packages.joined(separator: " ")
        switch viewModel.hostConfig.distro.packageManager {
        case .apt: return "sudo apt update && sudo apt install -y \(pkgs)"
        case .dnf: return "sudo dnf install -y \(pkgs)"
        case .pacman: return "sudo pacman -S --noconfirm \(pkgs)"
        case .zypper: return "sudo zypper install -y \(pkgs)"
        }
    }

    @ViewBuilder
    fileprivate var connectionQualityChip: some View {
        let quality = viewModel.connectionQuality
        let style: DSChipStyle =
            switch quality {
            case .excellent, .good: .statusSuccess
            case .fair: .statusWarning
            case .poor: .statusNeutral
            case .unknown: .statusNeutral
            }
        DSChip(text: quality.rawValue, style: style, icon: "antenna.radiowaves.left.and.right")
    }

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
    }

    fileprivate var metricsGrid: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: DS.cardSpacing),
            count: horizontalSizeClass == .regular ? 4 : 2
        )
        let aspectRatio: CGFloat = horizontalSizeClass == .regular ? 2.3 : 2.0

        return LazyVGrid(columns: columns, spacing: DS.cardSpacing) {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
            } label: {
                metricTileCPU
                    .aspectRatio(aspectRatio, contentMode: .fit)
            }
            .buttonStyle(.plain)

            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileMemory
                    .aspectRatio(aspectRatio, contentMode: .fit)
            }
            .buttonStyle(.plain)

            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileDisk
                    .aspectRatio(aspectRatio, contentMode: .fit)
            }
            .buttonStyle(.plain)

            metricTileSwap
                .aspectRatio(aspectRatio, contentMode: .fit)
        }
        .padding(.horizontal, DS.cardPadding)
    }

    @ViewBuilder
    fileprivate var fleetSnapshotSection: some View {
        if viewModel.servers.count > 1 {
            let groupedServers: [HostConfig] =
                viewModel.favoriteServerIDs.isEmpty
                ? viewModel.servers
                : viewModel.servers.filter { viewModel.favoriteServerIDs.contains($0.id) }
            let records = metricsStore.latestRecords(for: groupedServers.map(\.id))
            let totalServers = groupedServers.count
            let reportingCount = records.count

            VStack(alignment: .leading, spacing: 8) {
                DSSectionHeader(
                    title: viewModel.favoriteServerIDs.isEmpty ? "Fleet Snapshot" : "Favorites Snapshot"
                )
                Card {
                    if records.isEmpty {
                        CardRow(
                            title: "No history yet",
                            subtitle: "Switch to each server once to populate snapshot metrics.",
                            leadingIcon: "clock.badge.questionmark",
                            leadingIconColor: DS.textSecondary
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            CardRow(
                                title: "Servers reporting",
                                subtitle: "\(reportingCount) of \(totalServers)",
                                leadingIcon: "server.rack",
                                leadingIconColor: DS.accent
                            )
                            CardDivider()
                            HStack(spacing: 8) {
                                FleetMetricChip(
                                    title: "CPU",
                                    value: String(format: "%.0f%%", average(records.map(\.cpuUsage))),
                                    tint: cpuTint(average(records.map(\.cpuUsage)))
                                )
                                FleetMetricChip(
                                    title: "Memory",
                                    value: String(format: "%.0f%%", average(records.map(\.memoryUsage))),
                                    tint: tint(for: average(records.map(\.memoryUsage)))
                                )
                                FleetMetricChip(
                                    title: "Disk",
                                    value: String(format: "%.0f%%", average(records.map(\.diskUsage))),
                                    tint: tint(for: average(records.map(\.diskUsage)))
                                )
                            }
                            if let hottest = records.max(by: { $0.cpuUsage < $1.cpuUsage }) {
                                CardDivider()
                                CardRow(
                                    title: "Highest CPU",
                                    subtitle: viewModel.servers.first(where: { $0.id == hottest.serverId })?.displayName
                                        ?? "Unknown Server",
                                    value: String(format: "%.0f%%", hottest.cpuUsage),
                                    leadingIcon: "flame.fill",
                                    leadingIconColor: DS.warning,
                                    isMonospaced: true
                                )
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, DS.cardPadding)
        }
    }

    fileprivate var metricTileCPU: some View {
        let cpu = viewModel.overview
        let tint = cpuTint(cpu.cpuUsagePercent)

        let value = String(format: "%.0f%%", cpu.cpuUsagePercent)
        return MetricTile(title: "CPU", value: value, accent: tint)
    }

    private func temperatureText(_ reading: TemperatureReading?) -> String? {
        guard let temp = reading?.currentCelsius else { return nil }
        return String(format: "%.0f°C", temp)
    }

    fileprivate var metricTileMemory: some View {
        let overview = viewModel.overview
        let used = overview.memUsedBytes
        let total = overview.memTotalBytes
        let percent = percentage(used: used, total: total)
        return MetricTile(
            title: "Memory",
            value: "\(String(format: "%.0f", percent))%",
            accent: tint(for: percent)
        )
    }

    fileprivate var metricTileDisk: some View {
        let overview = viewModel.overview
        let used = overview.rootUsedBytes
        let total = overview.rootTotalBytes
        let percent = percentage(used: used, total: total)

        return MetricTile(
            title: "Disk",
            value: "\(String(format: "%.0f", percent))%",
            accent: tint(for: percent)
        )
    }

    fileprivate var metricTileSwap: some View {
        let used = viewModel.overview.swapUsedBytes
        let total = viewModel.overview.swapTotalBytes
        let percent = percentage(used: used, total: total)
        let hasSwap = total > 0

        return MetricTile(
            title: "Swap",
            value: hasSwap ? "\(String(format: "%.0f", percent))%" : "None",
            accent: hasSwap ? tint(for: percent) : DS.textSecondary
        )
    }

    fileprivate var trafficAndDiskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Storage Volumes")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    DiskChart(
                        used: viewModel.overview.rootUsedBytes,
                        total: viewModel.overview.rootTotalBytes,
                        title: "Root volume"
                    )

                    if !viewModel.overview.volumes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(viewModel.overview.volumes) { volume in
                                if volume.mountPoint != "/" {
                                    DiskChart(
                                        used: volume.usedBytes,
                                        total: volume.totalBytes,
                                        title: volume.mountPoint
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(DS.cardPadding)
            }
        }
        .padding(.horizontal, DS.cardPadding)  // Align with grid
        .padding(.top, 16)  // Proper spacing from metricsGrid
    }

    fileprivate var processSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Top Processes")
            Card {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Menu {
                            Button {
                                processSort = .cpu
                            } label: {
                                Label("Sort by CPU", systemImage: "cpu")
                            }
                            Button {
                                processSort = .memory
                            } label: {
                                Label("Sort by Memory", systemImage: "memorychip")
                            }
                            Button {
                                Task { await refreshProcessesIfPossible() }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(DS.textSecondary)
                        }
                        .padding(.trailing, DS.rowHorizontalPadding)
                        .padding(.top, 8)
                    }

                    if viewModel.processes.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield")
                                .foregroundStyle(.orange)
                            Text("Process list requires Sudo or permissions")
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(sortedProcesses.prefix(10)) { process in
                                ProcessRow(process: process)
                                if process.pid != sortedProcesses.prefix(10).last?.pid {
                                    CardDivider()
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, DS.cardPadding)  // Align with rest
    }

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

    private var connectionLabel: String {
        switch viewModel.connectionState {
        case .connected: return "Live"
        case .connecting: return "Connecting"
        case .disconnected: return "Offline"
        case .error: return "Error"
        }
    }

    private var connectionChipStyle: DSChipStyle {
        switch viewModel.connectionState {
        case .connected: return .statusSuccess
        case .connecting: return .statusWarning
        case .disconnected: return .statusNeutral
        case .error: return .statusNeutral
        }
    }

    private var connectionIcon: String {
        switch viewModel.connectionState {
        case .connected: return "bolt.fill"
        case .connecting: return "bolt.horizontal"
        case .disconnected: return "bolt.slash"
        case .error: return "exclamationmark.triangle"
        }
    }

    fileprivate var lastUpdatedText: String {
        guard let date = viewModel.lastUpdated else { return "--" }
        return date.formatted(
            .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    fileprivate func percentage(used: Int64, total: Int64) -> Double {
        guard total > 0 else { return 0 }
        return (Double(used) / Double(total)) * 100
    }

    fileprivate func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    fileprivate func cpuTint(_ value: Double) -> Color {
        switch value {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    fileprivate var sortedProcesses: [ProcessInfo] {
        switch processSort {
        case .cpu:
            return viewModel.processes.sorted { $0.cpuPercent > $1.cpuPercent }
        case .memory:
            return viewModel.processes.sorted { $0.memPercent > $1.memPercent }
        }
    }

    fileprivate func refreshProcessesIfPossible() async {
        guard viewModel.connectionState == .connected else { return }
        await viewModel.refreshTopProcesses()
    }

    fileprivate func missingPackages() -> [String] {
        guard viewModel.capabilitiesReady else { return [] }
        guard let caps = viewModel.capabilities else { return [] }
        var packages: [String] = []
        if !caps.hasSysstat { packages.append("sysstat") }
        if !caps.hasSensors { packages.append("lm-sensors") }

        if !caps.hasNvme { packages.append("nvme-cli") }
        if !caps.hasEthtool { packages.append("ethtool") }
        return packages
    }

    private func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }
}

private struct ProcessRow: View {
    let process: ProcessInfo

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(process.command)
                    .font(DS.rowTitleFont.weight(.semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("PID \(process.pid)")
                    Text("·")
                    Text(process.user)
                }
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.1f%% CPU", process.cpuPercent))
                    .font(DS.metricValueFont)
                    .foregroundStyle(process.cpuPercent > 50 ? DS.warning : DS.textPrimary)

                Text(String(format: "%.1f%% MEM", process.memPercent))
                    .font(DS.rowSubtitleFont.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }
}

struct DiskChart: View {
    let used: Int64
    let total: Int64
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(DS.rowTitleFont.weight(.semibold))
                Spacer()
                Text("\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))")
                    .font(DS.rowSubtitleFont.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DS.cardFillElevated)

                    Capsule()
                        .fill(tint)
                        .frame(width: max(0, min(geo.size.width * percent, geo.size.width)))
                }
            }
            .frame(height: 6)
        }
    }

    private var percent: Double {
        guard total > 0 else { return 0 }
        return Double(used) / Double(total)
    }

    private var tint: Color {
        switch percent * 100 {
        case ..<70: return DS.success
        case ..<90: return DS.warning
        default: return DS.destructive
        }
    }
}

private enum ProcessSort {
    case cpu
    case memory
}

private struct FleetMetricChip: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ToolsChecklistView: View {
    let capabilities: ServerCapabilities?

    var body: some View {
        VStack(spacing: 0) {
            toolRow(name: "sysstat", isInstalled: capabilities?.hasSysstat == true)
            CardDivider()
            toolRow(name: "lm-sensors", isInstalled: capabilities?.hasSensors == true)

            CardDivider()
            toolRow(name: "ethtool", isInstalled: capabilities?.hasEthtool == true)
        }
    }

    private func toolRow(name: String, isInstalled: Bool) -> some View {
        HStack {
            Text(name)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textPrimary)
            Spacer()
            if isInstalled {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.success)
            } else {
                Label("Missing", systemImage: "xmark.circle.fill")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.destructive)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, 8)
    }
}
