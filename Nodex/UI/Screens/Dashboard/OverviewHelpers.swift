//
//  OverviewHelpers.swift
//  Nodex

import SwiftUI

// MARK: - Helpers

extension OverviewView {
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
                    .foregroundStyle(DS.textSecondary)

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

// MARK: - Process Sort

enum ProcessSort {
    case cpu
    case memory
}
