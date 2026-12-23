//
//  OverviewStorageSection.swift
//  Nodex

import NodexCore
import SwiftUI

// MARK: - Storage Section

extension OverviewView {
    var storageSection: some View {
        VolumesCard(
            title: "Storage", volumes: viewModel.overview.volumes,
            observedAt: viewModel.overview.volumesObservedAt,
            isIncomplete: viewModel.overview.volumesIncomplete, now: readingNow)
    }
}

// MARK: - Volumes Card

/// The volumes of Overview and of the disk detail. The list outlives polls that could not read it, so once it
/// is old it says when it was measured and drops the condition colours.
struct VolumesCard: View {
    @Environment(AppViewModel.self) private var viewModel
    let title: String
    let volumes: [DiskVolume]
    let observedAt: Date?
    let isIncomplete: Bool
    let now: Date

    var body: some View {
        Card(title: title, footer: volumes.isEmpty ? nil : footer) {
            if isIncomplete {
                IncompleteVolumesNote()
            } else if volumes.isEmpty {
                Text(
                    MonitoringContextPolicy.awaitsReadings(viewModel.monitoringConnectionKind)
                        ? "No volumes reported yet. Storage appears after the first full poll."
                        : "Volumes not read yet. Connect to see them.")
                    .foregroundStyle(DS.textSecondary)
            }
            if let age = ReadingAge.note(observedAt: observedAt, now: now) {
                Label(age, systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(DS.textSecondary)
            }
            ForEach(volumes) { volume in
                VolumeRow(volume: volume, isCurrent: !MetricReadingPolicy.isStale(observedAt: observedAt, now: now))
            }
        }
    }

    private var footer: String {
        "Percentages are those of df and leave out space reserved for the system."
    }
}

/// The volumes below are not all of the server's, or not just measured.
struct IncompleteVolumesNote: View {
    var body: some View {
        Label(
            "The last check could not read every file system. A network drive may not be answering, so a volume can be missing or out of date.",
            systemImage: "exclamationmark.triangle"
        )
        .font(.subheadline)
        .foregroundStyle(DS.warning)
    }
}

// MARK: - Volume Row

/// The one volume row for Overview and the disk detail: full mount path (wrapping, never cut at the end),
/// filesystem, compact whole-number percentage and capacity that drops below the path when space is tight.
struct VolumeRow: View {
    let volume: DiskVolume
    /// False for an old reading, which shows no condition colour.
    let isCurrent: Bool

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
                Text(volume.usagePercent.map { MetricFormatPolicy.compactPercent($0) } ?? "Unknown")
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usagePercent)
            }

            if let percent = volume.usagePercent {
                ProgressView(value: min(max(percent / 100, 0), 1))
                    .tint(tint)
                    .animation(DS.valueChange, value: percent)
            }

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

    private var tint: Color {
        guard isCurrent, let percent = volume.usagePercent else { return DS.textSecondary }
        return MetricSeverityPolicy.percent(percent).color
    }
}

