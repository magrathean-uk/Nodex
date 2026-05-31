//
//  OverviewHelpers.swift
//  Nodex

import NodexCore
import SwiftUI

// MARK: - Helpers

extension OverviewView {
    @MainActor
    func refreshOverviewIfNeeded() async {
        guard viewModel.connectionState == .connected,
              viewModel.overviewFreshnessState() != .live,
              !overviewRefreshInProgress
        else { return }

        overviewRefreshInProgress = true
        defer { overviewRefreshInProgress = false }
        await viewModel.refreshMetricsNow()
    }

    func percentage(used: Int64, total: Int64) -> Double {
        guard total > 0 else { return 0 }
        return (Double(used) / Double(total)) * 100
    }

    func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    func cpuTint(_ value: Double) -> Color {
        switch value {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    func refreshCapabilitiesIfNeeded() async {
        guard viewModel.connectionState == .connected,
              !viewModel.capabilitiesReady,
              !capabilitiesRefreshInProgress else { return }
        capabilitiesRefreshInProgress = true
        await viewModel.refreshCapabilities()
        capabilitiesRefreshInProgress = false
    }

    func missingPackages() -> [String] {
        guard viewModel.capabilitiesReady else { return [] }
        guard let caps = viewModel.capabilities else { return [] }
        var packages: [String] = []
        if !caps.hasSysstat { packages.append("sysstat") }
        if !caps.hasSensors { packages.append("lm-sensors") }
        if !caps.hasNvme { packages.append("nvme-cli") }
        if !caps.hasEthtool { packages.append("ethtool") }
        if viewModel.hostConfig.tmuxEnabled && !caps.tmuxWorks { packages.append("tmux") }
        return packages
    }

    func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }
}

// MARK: - Process Row

struct ProcessRow: View {
    let process: ProcessInfo

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.m) {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(process.command)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)

                HStack(spacing: AppSpacing.xs + 2) {
                    Text("PID \(process.pid)")
                    Text("·")
                    Text(process.user)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: AppSpacing.xxs) {
                Text(String(format: "%.1f%%", process.cpuPercent))
                    .font(DS.metricCompactFont)
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: process.cpuPercent)

                Text(String(format: "%.1f%% MEM", process.memPercent))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: process.memPercent)
            }
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .frame(minHeight: AppLayout.rowMinHeight + AppSpacing.xs)
    }
}

// MARK: - Process Sort

enum ProcessSort {
    case cpu
    case memory
}
