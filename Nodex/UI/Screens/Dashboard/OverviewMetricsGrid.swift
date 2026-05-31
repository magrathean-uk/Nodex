//
//  OverviewMetricsGrid.swift
//  Nodex

import SwiftUI

// MARK: - Metrics Grid

extension OverviewView {
    var metricsGrid: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: DS.cardSpacing),
            count: horizontalSizeClass == .regular ? 4 : 2
        )

        return LazyVGrid(columns: columns, spacing: DS.cardSpacing) {
            NavigationLink {
                CpuDetailView(snapshot: viewModel.overview, history: viewModel.cpuHistory)
            } label: {
                metricTileCPU
            }
            .buttonStyle(.plain)
            .staggeredReveal(index: 0, trigger: viewModel.connectionState == .connected)

            NavigationLink {
                MemoryDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileMemory
            }
            .buttonStyle(.plain)
            .staggeredReveal(index: 1, trigger: viewModel.connectionState == .connected)

            NavigationLink {
                DiskDetailView(snapshot: viewModel.overview)
            } label: {
                metricTileDisk
            }
            .buttonStyle(.plain)
            .staggeredReveal(index: 2, trigger: viewModel.connectionState == .connected)

            metricTileSwap
                .staggeredReveal(index: 3, trigger: viewModel.connectionState == .connected)
        }
    }

    fileprivate var metricTileCPU: some View {
        let cpu = viewModel.overview
        let value = String(format: "%.0f%%", cpu.cpuUsagePercent)
        return MetricTile(title: "CPU", value: value, accent: DS.accentPrimary)
            .contentTransition(.numericText())
            .animation(DS.valueChange, value: cpu.cpuUsagePercent)
    }

    fileprivate var metricTileMemory: some View {
        let overview = viewModel.overview
        let used = overview.memUsedBytes
        let total = overview.memTotalBytes
        let percent = percentage(used: used, total: total)
        return MetricTile(
            title: "Memory",
            value: "\(String(format: "%.0f", percent))%",
            accent: DS.accentPrimary
        )
        .contentTransition(.numericText())
        .animation(DS.valueChange, value: percent)
    }

    fileprivate var metricTileDisk: some View {
        let overview = viewModel.overview
        let used = overview.rootUsedBytes
        let total = overview.rootTotalBytes
        let percent = percentage(used: used, total: total)
        return MetricTile(
            title: "Disk",
            value: "\(String(format: "%.0f", percent))%",
            accent: DS.accentPrimary
        )
        .contentTransition(.numericText())
        .animation(DS.valueChange, value: percent)
    }

    fileprivate var metricTileSwap: some View {
        let used = viewModel.overview.swapUsedBytes
        let total = viewModel.overview.swapTotalBytes
        let percent = percentage(used: used, total: total)
        let hasSwap = total > 0
        return MetricTile(
            title: "Swap",
            value: hasSwap ? "\(String(format: "%.0f", percent))%" : "None",
            accent: hasSwap ? DS.accentPrimary : DS.textSecondary
        )
        .contentTransition(.numericText())
        .animation(DS.valueChange, value: percent)
    }
}

// MARK: - Metrics Instructions / Unlock More Metrics

extension OverviewView {
    var metricsInstructionsSection: some View {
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
                        leadingIconColor: DS.textSecondary
                    )
                }
            )
        }

        let missing = missingPackages()
        // When all tools are installed (or not yet detected), hide the banner entirely.
        if viewModel.capabilitiesReady && missing.isEmpty {
            return AnyView(EmptyView())
        }

        // "Unlock More Metrics" callout — always shown when tools are missing
        return AnyView(
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: { showInstructions.toggle() }) {
                        HStack(spacing: AppSpacing.l) {
                            Image(systemName: "lock.open.fill")
                                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                                .foregroundStyle(DS.accentPrimary)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: AppSpacing.xxs + 1) {
                                Text("More Metrics Available")
                                    .font(DS.sectionFont)
                                    .foregroundStyle(DS.textPrimary)
                                Text("Upgrade to unlock thermal, NUMA, and advanced disk stats")
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(DS.textSecondary)
                                    .lineLimit(2)
                            }

                            Spacer(minLength: AppSpacing.s)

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
                        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                            .padding(AppSpacing.s + 2)
                            .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: AppCornerRadius.small))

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
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(DS.springSnappy, value: showInstructions)
            }
        )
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
        VStack(spacing: 0) {
            toolRow(name: "systemctl", isInstalled: capabilities?.hasSystemctl == true)
            CardDivider()
            toolRow(name: "journalctl", isInstalled: capabilities?.hasJournalctl == true)
            CardDivider()
            toolRow(name: "sudo", isInstalled: capabilities?.hasSudo == true)
            CardDivider()
            toolRow(name: "sysstat", isInstalled: capabilities?.hasSysstat == true)
            CardDivider()
            toolRow(name: "lm-sensors", isInstalled: capabilities?.hasSensors == true)
            CardDivider()
            toolRow(name: "ethtool", isInstalled: capabilities?.hasEthtool == true)
            CardDivider()
            toolRow(name: "tmux", isInstalled: capabilities?.tmuxWorks == true)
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
        .padding(.vertical, AppSpacing.s)
    }
}
