//
//  OverviewView.swift
//  Nodex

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
        ZStack {
            DS.appBackground.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    serverIdentityHeader
                    sudoSuggestionBanner
                    connectionBanner
                    metricsInstructionsSection
                    fleetSnapshotSection
                    metricsGrid
                    storageSection
                    processSection
                    alertsSummarySection
                    lastUpdatedFooter
                }
                .padding(.horizontal, DS.screenPadding)
                .padding(.top, DS.screenPadding)
                .padding(.bottom, DS.bottomContentInset + DS.screenPadding)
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
        }
        .navigationTitle("")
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
    }
}

// MARK: - Metrics Instructions / Unlock More Metrics

extension OverviewView {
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
                    VStack(alignment: .leading, spacing: 0) {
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

        // "Unlock More Metrics" callout — always shown when tools are missing
        return AnyView(
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: { showInstructions.toggle() }) {
                        HStack(spacing: 14) {
                            Image(systemName: "lock.open.fill")
                                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                                .foregroundStyle(DS.accentPrimary)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("More Metrics Available")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DS.textPrimary)
                                Text("Upgrade to unlock thermal, NUMA, and advanced disk stats")
                                    .font(.caption)
                                    .foregroundStyle(DS.textSecondary)
                                    .lineLimit(2)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: showInstructions ? "chevron.up" : "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                        .padding(.horizontal, DS.cardPadding)
                        .padding(.vertical, DS.rowVerticalPadding + 2)
                        .frame(maxWidth: .infinity, minHeight: DS.rowMinHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CardRowButtonStyle())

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
}

// MARK: - Fleet Snapshot

extension OverviewView {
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
                        VStack(alignment: .leading, spacing: 0) {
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
                            .padding(.horizontal, DS.cardPadding)
                            .padding(.vertical, 12)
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
        }
    }
}

// MARK: - Metrics Grid

extension OverviewView {
    fileprivate var metricsGrid: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: DS.cardSpacing),
            count: horizontalSizeClass == .regular ? 4 : 2
        )

        return LazyVGrid(columns: columns, spacing: DS.cardSpacing) {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
            } label: {
                metricTileCPU
                    .frame(height: 110)
            }
            .buttonStyle(.plain)

            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileMemory
                    .frame(height: 110)
            }
            .buttonStyle(.plain)

            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileDisk
                    .frame(height: 110)
            }
            .buttonStyle(.plain)

            metricTileSwap
                .frame(height: 110)
        }
    }

    fileprivate var metricTileCPU: some View {
        let cpu = viewModel.overview
        let value = String(format: "%.0f%%", cpu.cpuUsagePercent)
        return MetricTile(title: "CPU", value: value, accent: DS.accentPrimary)
    }

    fileprivate var metricTileMemory: some View {
        let overview = viewModel.overview
        let used = overview.memUsedBytes
        let total = overview.memTotalBytes
        let percent = percentage(used: used, total: total)
        return MetricTile(
            title: "Memory",
            value: "\(String(format: "%.0f", percent))%",
            accent: DS.textPrimary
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
            accent: DS.textPrimary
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
            accent: hasSwap ? DS.textPrimary : DS.textSecondary
        )
    }
}

// MARK: - Storage Section

extension OverviewView {
    fileprivate var storageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Storage")
            Card {
                VStack(spacing: 0) {
                    let allVolumes = allStorageVolumes
                    ForEach(Array(allVolumes.enumerated()), id: \.element.id) { index, volume in
                        VolumeProgressRow(volume: volume)
                        if index < allVolumes.count - 1 {
                            CardDivider()
                        }
                    }
                }
            }
        }
    }

    private var allStorageVolumes: [DiskVolume] {
        viewModel.overview.volumes
    }
}

// MARK: - Process Section

extension OverviewView {
    fileprivate var processSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DSSectionHeader(title: "Processes")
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
            }
            Card {
                VStack(spacing: 0) {
                    if viewModel.processes.isEmpty {
                        CardRow(
                            title: "Process list requires Sudo or permissions",
                            leadingIcon: "lock.shield",
                            leadingIconColor: DS.warning
                        )
                    } else {
                        ForEach(Array(sortedProcesses.prefix(10).enumerated()), id: \.element.pid) { index, process in
                            ProcessRow(process: process)
                            if index < min(sortedProcesses.count, 10) - 1 {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Alerts Summary

extension OverviewView {
    @ViewBuilder
    fileprivate var alertsSummarySection: some View {
        let alertCount = viewModel.alerts.count
        if alertCount > 0 {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: DS.leadingIconSize, weight: .semibold))
                        .foregroundStyle(DS.warning)

                    Text("\(alertCount) active \(alertCount == 1 ? "alert" : "alerts")")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DS.textPrimary)

                    Spacer()

                    Text("View alerts")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DS.accentPrimary)
                }
                .padding(.horizontal, DS.cardPadding)
                .padding(.vertical, DS.rowVerticalPadding + 2)
                .frame(minHeight: DS.rowMinHeight)
                .contentShape(Rectangle())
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

// MARK: - Helpers

extension OverviewView {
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

// MARK: - Volume Progress Row

private struct VolumeProgressRow: View {
    let volume: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(volume.mountPoint)
                        .font(.body.weight(.medium))
                        .foregroundStyle(DS.textPrimary)
                    Text(volume.fsType ?? "unknown")
                        .font(.caption)
                        .foregroundStyle(DS.textSecondary)
                }
                Spacer()
                Text("\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DS.surfaceTertiary)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(progressColor)
                        .frame(
                            width: max(0, min(geo.size.width * usageFraction, geo.size.width))
                        )
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.rowVerticalPadding + 2)
    }

    private var usageFraction: CGFloat {
        guard volume.totalBytes > 0 else { return 0 }
        return CGFloat(volume.usedBytes) / CGFloat(volume.totalBytes)
    }

    private var progressColor: Color {
        let pct = volume.usagePercent
        if pct > 95 { return DS.destructive }
        if pct > 85 { return DS.warning }
        return DS.accentPrimary
    }
}

// MARK: - Process Row

private struct ProcessRow: View {
    let process: ProcessInfo

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(process.command)
                    .font(.body.weight(.medium))
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("PID \(process.pid)")
                    Text("·")
                    Text(process.user)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.1f%%", process.cpuPercent))
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(DS.accentPrimary)

                Text(String(format: "%.1f%% MEM", process.memPercent))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .frame(minHeight: 60)
    }
}

// MARK: - Preserved Supporting Types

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
