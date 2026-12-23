//
//  OverviewMetricsGrid.swift
//  Nodex

import Charts
import NodexCore
import SwiftUI

// MARK: - Metrics Grid

extension OverviewView {
    var metricsGrid: some View {
        let overview = viewModel.overview
        let now = readingNow
        let memoryReading = MetricReadingPolicy.memory(used: overview.memUsedBytes, total: overview.memTotalBytes)
        let memoryMeasured = memoryReading != .waiting
        let cpuReading = MetricReadingPolicy.cpu(percent: overview.cpuUsagePercent, isWaiting: overview.cpuIsWaiting)
        let diskReading = MetricReadingPolicy.rootDisk(
            percent: overview.rootVolume?.usagePercent, observedAt: overview.volumesObservedAt, now: now)
        let swapReading = MetricReadingPolicy.swap(
            used: overview.swapUsedBytes, total: overview.swapTotalBytes, memoryMeasured: memoryMeasured)

        return Card(title: "Metrics") {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
                    .onAppear { NodexTelemetry.recordMetricView("cpu") }
            } label: {
                metricRow("CPU", systemImage: "cpu", reading: viewModel.agedCoreReading(cpuReading, now: now))
            }
            .accessibilityIdentifier("overview.reading.cpu")
            .id(Self.topRowID)
            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
                    .onAppear { NodexTelemetry.recordMetricView("memory") }
            } label: {
                metricRow(
                    "Memory", systemImage: "memorychip", reading: viewModel.agedCoreReading(memoryReading, now: now))
            }
            .accessibilityIdentifier("overview.reading.memory")
            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
                    .onAppear { NodexTelemetry.recordMetricView("disk") }
            } label: {
                metricRow("Disk", systemImage: "internaldrive", reading: diskReading)
            }
            .accessibilityIdentifier("overview.reading.disk")
            metricRow(
                "Swap", systemImage: "arrow.left.arrow.right", reading: viewModel.agedCoreReading(swapReading, now: now))
            uptimeRow(now: now, isMeasured: memoryMeasured)
        }
    }

    /// `isMeasured` tells a server that reports no uptime from one that has not been read.
    private func uptimeRow(now: Date, isMeasured: Bool) -> some View {
        let uptime = MetricFormatPolicy.uptime(seconds: viewModel.overview.uptimeSeconds)
        return LabeledContent {
            VStack(alignment: .trailing) {
                Text(uptime ?? (isMeasured ? "Unavailable" : viewModel.pendingReadingText))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                if uptime != nil, let measured = viewModel.lastUpdated,
                    viewModel.overviewFreshnessState(now: now) == .stale
                {
                    Text(ReadingAge.measured(at: measured))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } label: {
            Label("Uptime", systemImage: "timer")
        }
    }

    /// One metric: the system label, its value and a capacity gauge. Waiting, unavailable, cached and
    /// confirmed-absent readings each say so instead of showing a number that was not just measured.
    private func metricRow(_ title: String, systemImage: String, reading: ReadingDisplay) -> some View {
        let percent: Double? = {
            switch reading {
            case .value(let value), .stale(let value, _): value
            case .waiting, .unavailable, .absent: nil
            }
        }()
        return LabeledContent {
            HStack(spacing: AppSpacing.m) {
                if let percent {
                    Gauge(value: min(max(percent, 0), 100), in: 0...100) {
                        EmptyView()
                    }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(DS.accentPrimary)
                    .frame(width: 72)
                    .accessibilityHidden(true)
                }
                VStack(alignment: .trailing) {
                    Text(readingText(reading))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: percent)
                    if case .stale(_, let observedAt) = reading {
                        Text(ReadingAge.measured(at: observedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private func readingText(_ reading: ReadingDisplay) -> String {
        switch reading {
        case .value(let value), .stale(let value, _): String(format: "%.0f%%", value)
        case .waiting: viewModel.pendingReadingText
        case .unavailable: "Unavailable"
        case .absent: "None"
        }
    }
}

// MARK: - Recent trend

extension OverviewView {
    /// A compact CPU trend from the live samples, with a direct route to the full History screen.
    var trendSection: some View {
        let samples = viewModel.cpuHistory
        return Card(title: "Recent Trend") {
            if samples.count >= 2 {
                // The line breaks where nothing was measured; a sample alone between two breaks is a point.
                Chart(trendPoints(samples)) { point in
                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("CPU", point.value),
                        series: .value("Segment", point.segment)
                    )
                    .foregroundStyle(DS.accentPrimary)
                    if point.isIsolated {
                        PointMark(x: .value("Time", point.date), y: .value("CPU", point.value))
                            .symbolSize(30)
                            .foregroundStyle(DS.accentPrimary)
                    }
                }
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel("\(value.as(Int.self) ?? 0)%")
                    }
                }
                .frame(height: 96)
            } else {
                Text(
                    MonitoringContextPolicy.awaitsReadings(viewModel.monitoringConnectionKind)
                        ? "Collecting readings" : "Connect to see readings")
                    .foregroundStyle(DS.textSecondary)
            }
            NavigationLink {
                HistoryView()
            } label: {
                Label("History", systemImage: "chart.xyaxis.line")
            }
        }
    }

    private func trendPoints(_ samples: [ChartSample]) -> [ChartPlotPoint] {
        ChartSeriesPolicy.plot(
            samples, maxGap: ChartGapPolicy.liveMaxGap(pollInterval: viewModel.configuredPollInterval))
    }
}

// MARK: - Metrics Instructions

extension OverviewView {
    @ViewBuilder
    var metricsInstructionsSection: some View {
        let guidance = viewModel.capabilityGuidance
        if viewModel.connectionState != .connected || !guidance.showsGuidance {
            // The tools are checked over a connection, and its state has a card of its own. Confirmed complete
            // coverage has nothing to suggest either.
            EmptyView()
        } else {
            switch guidance.status {
            case .pending:
                Card {
                    CardRow(
                        title: "Enhanced tools",
                        subtitle: "Checking which utilities are installed",
                        leadingIcon: "bolt.horizontal",
                        leadingIconColor: DS.textSecondary,
                        accessory: { ProgressView().controlSize(.small) }
                    )
                }
            case .failed(let message):
                Card {
                    CardRow(
                        title: "Couldn't check installed tools",
                        subtitle: message,
                        leadingIcon: "exclamationmark.triangle.fill",
                        leadingIconColor: DS.warning,
                        accessory: {
                            Button("Retry") { retryCapabilityCheck() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    )
                }
            default:
                toolsGuidanceCard(guidance)
            }
        }
    }

    private func retryCapabilityCheck() {
        guard !capabilitiesRefreshInProgress else { return }
        capabilitiesRefreshInProgress = true
        Task {
            await viewModel.refreshCapabilities()
            capabilitiesRefreshInProgress = false
        }
    }

    /// Restricted access and confirmed missing utilities, from one set of confirmed facts.
    private func toolsGuidanceCard(_ guidance: CapabilityGuidance) -> some View {
        Card {
            DisclosureGroup(isExpanded: $showInstructions) {
                ToolsChecklistView(rows: guidance.checklist)
                if !guidance.restrictedMeasurements.isEmpty {
                    Text("Limited without sudo: " + guidance.restrictedMeasurements.joined(separator: ", ") + ". Other readings stay available.")
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
                    Button {
                        viewModel.openSelectedServerSettings()
                    } label: {
                        Label("Open server settings", systemImage: "gearshape")
                    }
                }
                if !guidance.missingPackages.isEmpty {
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
                        Text(installCommand(for: guidance.missingPackages) == nil
                            ? "Install with this server's package manager:"
                            : "Run on your server to install missing:")
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                        Text(installCommand(for: guidance.missingPackages)
                            ?? guidance.missingPackages.joined(separator: " "))
                            .font(DS.codeFont)
                            .textSelection(.enabled)
                    }
                    if let command = installCommand(for: guidance.missingPackages) {
                        ShareLink(item: command) {
                            Label("Share command", systemImage: "square.and.arrow.up")
                        }
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                viewModel.triggerHaptic(.selection)
                            })
                    }
                }
                Button {
                    retryCapabilityCheck()
                } label: {
                    LabeledContent {
                        if capabilitiesRefreshInProgress {
                            ProgressView()
                        }
                    } label: {
                        Label("Refresh detection", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(capabilitiesRefreshInProgress)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(guidance.missingPackages.isEmpty ? "Some Readings Are Limited" : "More Metrics Available")
                            .foregroundStyle(DS.textPrimary)
                        Text(guidanceSubtitle(guidance))
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                    }
                } icon: {
                    Image(systemName: "lock.open.fill")
                        .foregroundStyle(DS.accentPrimary)
                }
            }
        }
    }

    private func guidanceSubtitle(_ guidance: CapabilityGuidance) -> String {
        let missing = guidance.checklist.filter { $0.isInstallable && $0.state == .missing }.map(\.measurement)
        var parts: [String] = []
        if !missing.isEmpty { parts.append("Install utilities for " + missing.joined(separator: ", ").lowercased()) }
        if !guidance.restrictedMeasurements.isEmpty { parts.append("sudo access is not set up") }
        return parts.joined(separator: "; ")
    }

    /// Nil when the probe found none of the package managers Nodex knows, as on Alpine: a command for another
    /// one would not run there.
    fileprivate func installCommand(for packages: [String]) -> String? {
        let pkgs = packages.joined(separator: " ")
        let probed = viewModel.capabilities
        guard let manager = probed == nil ? viewModel.hostConfig.distro.packageManager : probed?.packageManager
        else { return nil }
        switch manager {
        case .apt: return "sudo apt update && sudo apt install -y \(pkgs)"
        case .dnf: return "sudo dnf install -y \(pkgs)"
        case .pacman: return "sudo pacman -S --noconfirm \(pkgs)"
        case .zypper: return "sudo zypper install -y \(pkgs)"
        }
    }
}

// MARK: - Tools Checklist

private struct ToolsChecklistView: View {
    let rows: [CapabilityChecklistRow]

    var body: some View {
        ForEach(rows, id: \.name) { row in
            LabeledContent(row.name) {
                switch row.state {
                case .installed:
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(DS.success)
                case .missing:
                    Label("Missing", systemImage: "xmark.circle.fill")
                        .foregroundStyle(DS.destructive)
                case .unverified:
                    Label("Not checked", systemImage: "questionmark.circle")
                        .foregroundStyle(DS.textSecondary)
                }
            }
        }
    }
}
