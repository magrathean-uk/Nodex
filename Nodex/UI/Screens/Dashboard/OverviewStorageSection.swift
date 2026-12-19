//
//  OverviewStorageSection.swift
//  Nodex

import NodexCore
import SwiftUI

// MARK: - Storage Section

extension OverviewView {
    var storageSection: some View {
        Card(title: "Storage") {
            let allVolumes = allStorageVolumes
            if allVolumes.isEmpty {
                Text("No volumes reported yet. Storage appears after the first full poll.")
                    .foregroundStyle(DS.textSecondary)
            }
            ForEach(allVolumes) { volume in
                VolumeRow(volume: volume)
            }
        }
    }

    fileprivate var allStorageVolumes: [DiskVolume] {
        viewModel.overview.volumes
    }
}

// MARK: - Volume Row

/// The one volume row for Overview and the disk detail: full mount path (wrapping, never cut at the end),
/// filesystem, compact whole-number percentage and capacity that drops below the path when space is tight.
struct VolumeRow: View {
    let volume: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.s) {
                Text(volume.mountPoint)
                    .font(.headline)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                if volume.mountPoint == "/" {
                    DSChip(text: "root", style: .tagAccent)
                }
                Spacer(minLength: AppSpacing.s)
                Text(MetricFormatPolicy.compactPercent(volume.usagePercent))
                    .monospacedDigit()
                    .foregroundStyle(severity.color)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usagePercent)
            }

            ProgressView(value: usageFraction)
                .tint(severity.color)
                .animation(DS.valueChange, value: usageFraction)

            ViewThatFits(in: .horizontal) {
                HStack {
                    filesystem
                    Spacer(minLength: AppSpacing.s)
                    capacity
                }
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    filesystem
                    capacity
                }
            }
        }
    }

    private var filesystem: some View {
        Text(volume.fsType ?? "unknown")
            .font(DS.rowSubtitleFont)
            .foregroundStyle(DS.textSecondary)
    }

    private var capacity: some View {
        Text("\(MetricFormatPolicy.capacity(volume.usedBytes)) / \(MetricFormatPolicy.capacity(volume.totalBytes))")
            .font(DS.rowSubtitleFont.monospacedDigit())
            .foregroundStyle(DS.textSecondary)
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(.numericText())
            .animation(DS.valueChange, value: volume.usedBytes)
    }

    private var severity: MetricSeverity {
        MetricSeverityPolicy.percent(volume.totalBytes > 0 ? volume.usagePercent : nil)
    }

    private var usageFraction: Double {
        guard volume.totalBytes > 0 else { return 0 }
        let fraction = Double(volume.usedBytes) / Double(volume.totalBytes)
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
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
