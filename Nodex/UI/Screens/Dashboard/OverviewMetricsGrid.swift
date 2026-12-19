//
//  OverviewMetricsGrid.swift
//  Nodex

import NodexCore
import SwiftUI

// MARK: - Metrics Grid

extension OverviewView {
    var metricsGrid: some View {
        let overview = viewModel.overview
        let now = Date()
        let memoryReading = MetricReadingPolicy.memory(used: overview.memUsedBytes, total: overview.memTotalBytes)
        let memoryMeasured = memoryReading != .waiting
        let cpuReading = MetricReadingPolicy.cpu(percent: overview.cpuUsagePercent, isWaiting: overview.cpuIsWaiting)
        let diskReading = MetricReadingPolicy.rootDisk(
            used: overview.rootUsedBytes, total: overview.rootTotalBytes,
            observedAt: overview.rootObservedAt, now: now)
        let swapReading = MetricReadingPolicy.swap(
            used: overview.swapUsedBytes, total: overview.swapTotalBytes, memoryMeasured: memoryMeasured)

        return Card(title: "Metrics") {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
                    .onAppear { NodexTelemetry.recordMetricView("cpu") }
            } label: {
                metricRow("CPU", systemImage: "cpu", reading: cpuReading)
            }
            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
                    .onAppear { NodexTelemetry.recordMetricView("memory") }
            } label: {
                metricRow("Memory", systemImage: "memorychip", reading: memoryReading)
            }
            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
                    .onAppear { NodexTelemetry.recordMetricView("disk") }
            } label: {
                metricRow("Disk", systemImage: "internaldrive", reading: diskReading)
            }
            metricRow("Swap", systemImage: "arrow.left.arrow.right", reading: swapReading)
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
                        Text("Measured \(observedAt.formatted(.relative(presentation: .named)))")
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
        case .waiting: "Waiting"
        case .unavailable: "Unavailable"
        case .absent: "None"
        }
    }
}

// MARK: - Metrics Instructions

extension OverviewView {
    @ViewBuilder
    var metricsInstructionsSection: some View {
        let missing = missingPackages()
        if viewModel.connectionState != .connected {
            Card {
                CardRow(
                    title: "Enhanced tools",
                    subtitle: enhancedToolsSubtitle,
                    leadingIcon: "bolt.horizontal",
                    leadingIconColor: DS.textSecondary
                )
            }
        } else if viewModel.capabilitiesReady && missing.isEmpty {
            // When all tools are installed, hide the section entirely.
            EmptyView()
        } else {
            // Show the server tools needed to enable additional metrics.
            Card {
                DisclosureGroup(isExpanded: $showInstructions) {
                    ToolsChecklistView(capabilities: viewModel.capabilities)
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
                        Text("Run on your server to install missing:")
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                        Text(installCommand(for: missing))
                            .font(DS.codeFont)
                            .textSelection(.enabled)
                    }
                    ShareLink(item: installCommand(for: missing)) {
                        Label("Share command", systemImage: "square.and.arrow.up")
                    }
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            viewModel.triggerHaptic(.selection)
                        })
                    Button {
                        capabilitiesRefreshInProgress = true
                        Task {
                            await viewModel.refreshCapabilities()
                            capabilitiesRefreshInProgress = false
                        }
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
                            Text("More Metrics Available")
                                .foregroundStyle(DS.textPrimary)
                            Text("Install server utilities for thermal, NUMA, and advanced disk metrics")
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
    }

    private var enhancedToolsSubtitle: String {
        switch viewModel.connectionState {
        case .connecting:
            return "Checking once connected"
        case .error(let message):
            return message
        default:
            return "Connect to detect installed utilities"
        }
    }

    fileprivate func installCommand(for packages: [String]) -> String {
        let pkgs =
            packages.isEmpty
            ? "sysstat lm-sensors ethtool" : packages.joined(separator: " ")
        let manager = viewModel.capabilities?.packageManager ?? viewModel.hostConfig.distro.packageManager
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
    let capabilities: ServerCapabilities?

    var body: some View {
        toolRow(name: "systemctl", isInstalled: capabilities?.hasSystemctl == true)
        toolRow(name: "journalctl", isInstalled: capabilities?.hasJournalctl == true)
        toolRow(name: "sudo", isInstalled: capabilities?.hasSudo == true)
        toolRow(name: "sysstat", isInstalled: capabilities?.hasSysstat == true)
        toolRow(name: "lm-sensors", isInstalled: capabilities?.hasSensors == true)
        toolRow(name: "ethtool", isInstalled: capabilities?.hasEthtool == true)
        toolRow(name: "tmux", isInstalled: capabilities?.tmuxWorks == true)
    }

    private func toolRow(name: String, isInstalled: Bool) -> some View {
        LabeledContent(name) {
            if isInstalled {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(DS.success)
            } else {
                Label("Missing", systemImage: "xmark.circle.fill")
                    .foregroundStyle(DS.destructive)
            }
        }
    }
}
