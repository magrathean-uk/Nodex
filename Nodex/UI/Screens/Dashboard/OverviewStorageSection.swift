//
//  OverviewStorageSection.swift
//  Nodex

import SwiftUI

// MARK: - Storage Section

extension OverviewView {
    var storageSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
            .transition(.opacity.combined(with: .scale(scale: 0.97)))
            .animation(DS.springSnappy, value: allStorageVolumes.count)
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
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text(volume.fsType ?? "unknown")
                        .font(DS.captionFont)
                        .foregroundStyle(DS.textSecondary)
                }
                Spacer()
                Text("\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))")
                    .font(DS.monoFont)
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usedBytes)
            }

            GeometryReader { geo in
                let width = geo.size.width.isFinite ? max(0, geo.size.width) : 0
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DS.surfaceTertiary)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(progressColor)
                        .frame(
                            width: width * usageFraction
                        )
                        .animation(DS.valueChange, value: usageFraction)
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.rowVerticalPadding + 2)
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
        return DS.textSecondary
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

            GeometryReader { geo in
                let width = geo.size.width.isFinite ? max(0, geo.size.width) : 0
                let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                ZStack(alignment: .leading) {
                    shape
                        .fill(DS.cardFillElevated)

                    shape
                        .fill(tint)
                        .frame(width: width * percent)
                        .animation(DS.valueChange, value: percent)
                }
            }
            .frame(height: 6)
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
