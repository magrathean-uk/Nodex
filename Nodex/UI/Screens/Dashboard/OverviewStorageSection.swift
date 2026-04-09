//
//  OverviewStorageSection.swift
//  Nodex

import SwiftUI

// MARK: - Storage Section

extension OverviewView {
    var storageSection: some View {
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
            .transition(.opacity.combined(with: .scale(scale: 0.97)))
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
        return DS.textSecondary
    }
}

// MARK: - Disk Chart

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
