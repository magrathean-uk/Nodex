//
//  OverviewView.swift
//  Nodex
//

import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.verticalSizeClass) private var vSizeClass
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var processSort: ProcessSort = .cpu
    @State private var capabilitiesRefreshInProgress = false
    @State private var showInstructions = false
    @State private var animationTrigger = UUID()
    @Namespace private var animation
    
    var body: some View {
        AppShell {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xxl) {
                    // Content cluster: header + metrics + primary actions
                    VStack(alignment: .leading, spacing: Spacing.xl) {
                        headerSection
                            .staggeredReveal(index: 0, trigger: animationTrigger)
                        metricsInstructionsSection
                            .staggeredReveal(index: 1, trigger: animationTrigger)
                        connectionBanner
                            .staggeredReveal(index: 2, trigger: animationTrigger)
                        metricsGrid
                            .staggeredReveal(index: 3, trigger: animationTrigger)
                    }

                    // Secondary content
                    VStack(alignment: .leading, spacing: Spacing.xxl) {
                        trafficAndDiskSection
                            .staggeredReveal(index: 4, trigger: animationTrigger)
                        processSection
                            .staggeredReveal(index: 5, trigger: animationTrigger)
                        lastUpdatedFooter
                            .staggeredReveal(index: 6, trigger: animationTrigger)
                    }
                }
                .padding(.horizontal, Spacing.screenPadding)
                .padding(.vertical, Spacing.xl)
            }
            .coordinateSpace(name: "overviewScroll")
            .onScrollOffset(in: "overviewScroll", perform: onScroll)
        }
        .hapticRefreshable { await viewModel.connect() }
        .navigationTitle(viewModel.hostConfig.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshProcessesIfPossible() }
        .onChange(of: viewModel.connectionState) { _, _ in
            Task { await refreshProcessesIfPossible() }
        }
        .onAppear {
            animationTrigger = UUID()
            if !viewModel.capabilitiesReady && !capabilitiesRefreshInProgress {
                capabilitiesRefreshInProgress = true
                Task {
                    await viewModel.refreshCapabilities()
                    capabilitiesRefreshInProgress = false
                }
            }
        }
    }
}

private extension OverviewView {
    var headerSection: some View {
        // Content cluster header: status chips only
        HStack(spacing: Spacing.s) {
            Chip(text: viewModel.hostConfig.distro.displayName, color: .semanticBlue, icon: "desktopcomputer")
            Chip(text: connectionLabel, color: connectionColor, icon: connectionIcon)
        }
        .padding(.top, Spacing.s)
        .scaleEffect(vSizeClass == .compact ? 0.9 : 1.0, anchor: .leading)
    }
    
    var metricsInstructionsSection: some View {
        let missing = missingPackages()
        if viewModel.capabilitiesReady && missing.isEmpty {
            return AnyView(
                GlassCard(padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.semanticGreen)
                        Text("Enhanced tools installed")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            )
        }
        
        return AnyView(
            GlassCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Button(action: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            showInstructions.toggle()
                        }
                    }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Unlock More Metrics")
                                    .font(AppTypography.headline)
                                    .foregroundStyle(.primary)
                                Text("Install standard tools to see temperature & health")
                                    .font(AppTypography.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: showInstructions ? "chevron.up" : "chevron.down")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    
                    if showInstructions {
                        VStack(alignment: .leading, spacing: 12) {
                            Divider().background(Color.white.opacity(0.1))
                            
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Run on your server:")
                                    .font(AppTypography.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                                
                                HStack {
                                    Text(installCommand(for: missing))
                                        .font(AppTypography.code)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        UIPasteboard.general.string = installCommand(for: missing)
                                        HapticManager.success()
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                    }
                                }
                                .padding(12)
                                .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                            }
                            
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
                                        .font(AppTypography.caption.weight(.bold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        )
    }
    
    func installCommand(for packages: [String]) -> String {
        let pkgs = packages.isEmpty ? "sysstat lm-sensors smartmontools ethtool" : packages.joined(separator: " ")
        switch viewModel.hostConfig.distro.packageManager {
        case .apt: return "sudo apt update && sudo apt install -y \(pkgs)"
        case .dnf: return "sudo dnf install -y \(pkgs)"
        case .pacman: return "sudo pacman -S --noconfirm \(pkgs)"
        case .zypper: return "sudo zypper install -y \(pkgs)"
        }
    }
    
    @ViewBuilder
    var connectionQualityChip: some View {
        let quality = viewModel.connectionQuality
        let color: Color = switch quality {
        case .excellent, .good: .semanticGreen
        case .fair: .semanticYellow
        case .poor: .semanticRed
        case .unknown: .secondary
        }
        Chip(text: quality.rawValue, color: color, icon: "antenna.radiowaves.left.and.right")
    }
    
    @ViewBuilder
    var connectionBanner: some View {
        switch viewModel.connectionState {
        case .connected:
            if viewModel.isReconnecting {
                banner(systemImage: "arrow.triangle.2.circlepath", title: "Reconnecting...", color: .orange, showProgress: true)
            }
        case .connecting:
            banner(systemImage: "bolt.horizontal", title: "Connecting…", color: .semanticBlue, showProgress: true)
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
                color: .semanticRed,
                showProgress: viewModel.isReconnecting,
                action: viewModel.isReconnecting ? nil : { Task { await viewModel.retryConnection() } }
            )
        }
    }
    
    func banner(systemImage: String, title: String, color: Color, showProgress: Bool = false, action: (() -> Void)? = nil) -> some View {
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(color)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppTypography.headline)
                    if showProgress {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(color)
                            .scaleEffect(0.8)
                    }
                }
                Spacer()
                if let action {
                    Button("Connect", action: action)
                        .buttonStyle(.borderedProminent)
                        .tint(color)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
            }
        }
    }
    
    var metricsGrid: some View {
        let columns = [GridItem(.flexible(), spacing: Spacing.m), GridItem(.flexible(), spacing: Spacing.m)]
        return LazyVGrid(columns: columns, spacing: Spacing.m) {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
            } label: {
                metricTileCPU
            }
            .buttonStyle(.plain)

            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileMemory
            }
            .buttonStyle(.plain)

            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileDisk
            }
            .buttonStyle(.plain)

            metricTileSwap
        }
    }
    
    var metricTileCPU: some View {
        let cpu = viewModel.overview
        let tint = cpuTint(cpu.cpuUsagePercent)
        let tempReading = viewModel.temperatures.cpu
        
        return MetricTile(
            title: "CPU",
            icon: "cpu",
            value: String(format: "%.0f%%", cpu.cpuUsagePercent),
            subtitle: temperatureText(tempReading),
            progress: min(1, cpu.cpuUsagePercent / 100),
            color: tint
        )
    }
    
    private func temperatureText(_ reading: TemperatureReading?) -> String? {
        guard let temp = reading?.currentCelsius else { return nil }
        return String(format: "%.0f°C", temp)
    }
    
    var metricTileMemory: some View {
        let overview = viewModel.overview
        let used = overview.memUsedBytes
        let total = overview.memTotalBytes
        let percent = percentage(used: used, total: total)
        return MetricTile(
            title: "Memory",
            icon: "memorychip",
            value: "\(String(format: "%.0f", percent))%",
            subtitle: "\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))",
            progress: percent / 100,
            color: tint(for: percent)
        )
    }
    
    var metricTileDisk: some View {
        let overview = viewModel.overview
        let used = overview.rootUsedBytes
        let total = overview.rootTotalBytes
        let percent = percentage(used: used, total: total)
        
        return MetricTile(
            title: "Disk",
            icon: "internaldrive",
            value: "\(String(format: "%.0f", percent))%",
            subtitle: "\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))",
            progress: percent / 100,
            color: tint(for: percent)
        )
    }
    
    var metricTileSwap: some View {
        let used = viewModel.overview.swapUsedBytes
        let total = viewModel.overview.swapTotalBytes
        let percent = percentage(used: used, total: total)
        let hasSwap = total > 0
        
        return MetricTile(
            title: "Swap",
            icon: "arrow.triangle.2.circlepath.circle",
            value: hasSwap ? "\(String(format: "%.0f", percent))%" : "None",
            subtitle: hasSwap ? "\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))" : "Not configured",
            progress: hasSwap ? percent / 100 : 0,
            color: hasSwap ? tint(for: percent) : .secondary
        )
    }
    
    var trafficAndDiskSection: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: Spacing.l) {
                SectionHeader(title: "Storage Volumes")
                    .font(AppTypography.heading)

                DiskChart(
                    used: viewModel.overview.rootUsedBytes,
                    total: viewModel.overview.rootTotalBytes,
                    title: "Root volume"
                )

                if !viewModel.overview.volumes.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.m) {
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
        }
    }
    
    var processSection: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack {
                    SectionHeader(title: "Top Processes")
                        .font(AppTypography.heading)
                    Spacer()

                    Menu {
                        Button { processSort = .cpu } label: {
                            Label("Sort by CPU", systemImage: "cpu")
                        }
                        Button { processSort = .memory } label: {
                            Label("Sort by Memory", systemImage: "memorychip")
                        }
                        Button {
                            Task { await refreshProcessesIfPossible() }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }

                if viewModel.processes.isEmpty {
                    Text("No process data available")
                        .font(AppTypography.caption)
                        .foregroundStyle(SurfaceColor.textSecondary)
                        .padding(.vertical, Spacing.s)
                } else {
                    VStack(spacing: 0) {
                        ForEach(sortedProcesses.prefix(10)) { process in
                            ProcessRow(process: process)
                            if process.pid != sortedProcesses.prefix(10).last?.pid {
                                Divider()
                                    .background(SurfaceColor.separator)
                            }
                        }
                    }
                }
            }
        }
    }
    
    var lastUpdatedFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.caption2)
            Text("Updated: \(lastUpdatedText)")
                .font(.caption)
            Spacer()
            NavigationLink {
                HistoryView()
            } label: {
                HStack(spacing: 4) {
                    Text("View History")
                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.secondary)
    }
    
    private var connectionLabel: String {
        switch viewModel.connectionState {
        case .connected: return "Live"
        case .connecting: return "Connecting"
        case .disconnected: return "Offline"
        case .error: return "Error"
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
    
    private var connectionColor: Color {
        switch viewModel.connectionState {
        case .connected: return .semanticGreen
        case .connecting: return .semanticYellow
        case .disconnected: return .secondary
        case .error: return .semanticRed
        }
    }
    
    var lastUpdatedText: String {
        guard let date = viewModel.lastUpdated else { return "--" }
        return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }
    
    func percentage(used: Int64, total: Int64) -> Double {
        guard total > 0 else { return 0 }
        return (Double(used) / Double(total)) * 100
    }
    
    func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return .semanticGreen
        case ..<85: return .semanticYellow
        default: return .semanticRed
        }
    }
    
    func cpuTint(_ value: Double) -> Color {
        switch value {
        case ..<60: return .semanticGreen
        case ..<85: return .semanticYellow
        default: return .semanticRed
        }
    }
    
    var sortedProcesses: [ProcessInfo] {
        switch processSort {
        case .cpu:
            return viewModel.processes.sorted { $0.cpuPercent > $1.cpuPercent }
        case .memory:
            return viewModel.processes.sorted { $0.memPercent > $1.memPercent }
        }
    }
    
    func refreshProcessesIfPossible() async {
        guard viewModel.connectionState == .connected else { return }
        await viewModel.refreshTopProcesses()
    }
    
    func missingPackages() -> [String] {
        guard viewModel.capabilitiesReady else { return [] }
        guard let caps = viewModel.capabilities else { return [] }
        var packages: [String] = []
        if !caps.hasSysstat { packages.append("sysstat") }
        if !caps.hasSensors { packages.append("lm-sensors") }
        if !caps.hasSmart { packages.append("smartmontools") }
        if !caps.hasNvme { packages.append("nvme-cli") }
        if !caps.hasEthtool { packages.append("ethtool") }
        return packages
    }
}

private struct ProcessRow: View {
    let process: ProcessInfo
    
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(process.command)
                    .font(AppTypography.subheadline.weight(.medium))
                    .lineLimit(1)
                
                HStack(spacing: 6) {
                    Text("PID \(process.pid)")
                    Text("·")
                    Text(process.user)
                }
                .font(AppTypography.caption)
                .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.1f%% CPU", process.cpuPercent))
                    .font(AppTypography.subheadline.weight(.bold))
                    .foregroundStyle(process.cpuPercent > 50 ? Color.semanticYellow : .primary)
                
                Text(String(format: "%.1f%% MEM", process.memPercent))
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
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
                    .font(AppTypography.subheadline.weight(.medium))
                Spacer()
                Text("\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))")
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.1))
                    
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
        case ..<70: return .semanticGreen
        case ..<90: return .semanticYellow
        default: return .semanticRed
        }
    }
}

private enum ProcessSort {
    case cpu
    case memory
}
