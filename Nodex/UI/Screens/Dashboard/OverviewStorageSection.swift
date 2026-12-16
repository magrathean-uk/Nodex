//
//  OverviewStorageSection.swift
//  Nodex

import SwiftUI

// MARK: - Storage Section

extension OverviewView {
    var storageSection: some View {
        Card(title: "Storage") {
            let allVolumes = allStorageVolumes
            ForEach(allVolumes) { volume in
                VolumeProgressRow(volume: volume)
            }
        }
    }

    fileprivate var allStorageVolumes: [DiskVolume] {
        viewModel.overview.volumes
    }
}

// MARK: - Volume Progress Row

private struct VolumeProgressRow: View {
    let volume: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text(volume.mountPoint)
                        .foregroundStyle(DS.textPrimary)
                    Text(volume.fsType ?? "unknown")
                        .font(.footnote)
                        .foregroundStyle(DS.textSecondary)
                }
                Spacer()
                Text("\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usedBytes)
            }

            ProgressView(value: usageFraction)
                .tint(progressColor)
                .animation(DS.valueChange, value: usageFraction)
        }
    }

    private var usageFraction: CGFloat {
        guard volume.totalBytes > 0 else { return 0 }
        let fraction = CGFloat(volume.usedBytes) / CGFloat(volume.totalBytes)
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    private var progressColor: Color {
        let pct = volume.usagePercent
        if pct > 95 { return DS.destructive }
        if pct > 85 { return DS.warning }
        return DS.accentPrimary
    }
}

// MARK: - Disk Chart

struct DiskChart: View {
    let used: Int64
    let total: Int64
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                Text(title)
                    .font(DS.rowTitleFont.weight(.semibold))
                Spacer()
                Text("\(ByteFormatter.bytes(used)) / \(ByteFormatter.bytes(total))")
                    .font(DS.rowSubtitleFont.monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: used)
            }

            ProgressView(value: percent)
                .tint(tint)
                .animation(DS.valueChange, value: percent)
        }
    }

    private var percent: Double {
        guard total > 0 else { return 0 }
        let value = Double(used) / Double(total)
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    private var tint: Color {
        switch percent * 100 {
        case ..<70: return DS.success
        case ..<90: return DS.warning
        default: return DS.destructive
        }
    }
}
