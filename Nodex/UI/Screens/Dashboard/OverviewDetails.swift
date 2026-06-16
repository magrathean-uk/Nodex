//
//  OverviewDetails.swift
//  Nodex
//

import Observation
import SwiftUI

struct CpuDetailView: View {
    let snapshot: OverviewMetrics
    var history: [Double] = []
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        ScreenScaffold {
            summarySection
            if snapshot.cpuTemperature != nil {
                temperatureSection
            }
            coreSection
        }
        .navigationTitle("CPU Detail")
        .task {
            await viewModel.refreshTopProcesses()
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Summary")
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    Text("Total Usage")
                        .font(DS.eyebrowFont)
                        .tracking(AppTracking.eyebrow)
                        .textCase(.uppercase)
                        .foregroundStyle(DS.textSecondary)
                    HStack(alignment: .center, spacing: AppSpacing.m) {
                        Text(String(format: "%.1f%%", snapshot.cpuUsagePercent))
                            .font(DS.heroMetricFont)
                            .foregroundStyle(tint(for: snapshot.cpuUsagePercent))
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: snapshot.cpuUsagePercent)
                        Spacer()
                        if !history.isEmpty {
                            Sparkline(data: history, color: tint(for: snapshot.cpuUsagePercent))
                                .frame(width: 120, height: 40)
                        }
                    }
                    CardDivider()
                    HStack(spacing: AppSpacing.xxl) {
                        loadStat(label: "1m", value: snapshot.load1)
                        loadStat(label: "5m", value: snapshot.load5)
                        loadStat(label: "15m", value: snapshot.load15)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private var temperatureSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Temperature")
            Card {
                let temp = snapshot.cpuTemperature
                let current = temp?.currentCelsius
                CardRow(
                    title: "CPU Temperature",
                    leadingIcon: "thermometer.medium",
                    leadingIconColor: current.map(tempColor) ?? DS.accentPrimary,
                    accessory: {
                        Text(current.map { String(format: "%.1f°C", $0) } ?? "—")
                            .font(DS.metricValueFont)
                            .foregroundStyle(current.map(tempColor) ?? DS.textSecondary)
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: current ?? 0)
                    }
                )
            }
        }
    }

    private var coreSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Per Core")
            Card {
                VStack(spacing: 0) {
                    if snapshot.cpuCores.isEmpty {
                        Text("Per-core data not reported")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(DS.cardPadding)
                    } else {
                        ForEach(snapshot.cpuCores) { core in
                            CoreUsageRow(core: core)
                            if core.id != snapshot.cpuCores.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadStat(label: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(String(format: "%.2f", value))
                .font(DS.metricValueFont)
                .foregroundStyle(DS.textPrimary)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
    }

    private func tint(for percent: Double) -> Color {
        switch percent {
        case ..<60: return DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    private func tempColor(_ temp: Double) -> Color {
        if temp >= 80 { return DS.destructive }
        if temp >= 60 { return DS.warning }
        return DS.success
    }
}

private struct CoreUsageRow: View {
    let core: CpuCoreLoad

    var body: some View {
        HStack(spacing: AppSpacing.m) {
            Text("Core \(core.id)")
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .frame(width: 52, alignment: .leading)

            GeometryReader { geo in
                let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                ZStack(alignment: .leading) {
                    shape
                        .fill(DS.cardFillElevated)
                    shape
                        .fill(color(for: fraction))
                        .frame(width: max(0, min(geo.size.width * fraction, geo.size.width)))
                        .animation(DS.valueChange, value: fraction)
                }
            }
            .frame(height: 6)

            Text(String(format: "%.0f%%", core.usagePercent))
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .frame(width: 48, alignment: .trailing)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: core.usagePercent)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }

    private var fraction: Double {
        guard core.usagePercent.isFinite else { return 0 }
        return max(0, min(core.usagePercent / 100, 1))
    }

    private func color(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: return DS.success
        case ..<0.85: return DS.warning
        default: return DS.destructive
        }
    }
}

struct MemoryDetailView: View {
    let snapshot: OverviewMetrics

    private var realUsed: Int64 {
        let available =
            snapshot.memAvailableBytes
            ?? (snapshot.memFreeBytes + snapshot.memBuffersBytes + snapshot.memCachedBytes)
        return max(0, snapshot.memTotalBytes - available)
    }

    private var cacheBytes: Int64 {
        snapshot.memBuffersBytes + snapshot.memCachedBytes
    }

    private var freeComponent: Int64 {
        max(0, snapshot.memTotalBytes - realUsed - cacheBytes)
    }

    var body: some View {
        ScreenScaffold {
            memorySection
        }
        .navigationTitle("Memory Detail")
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Memory Usage")
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.l) {
                    HStack {
                        ChartRing(
                            value: Double(realUsed), total: Double(snapshot.memTotalBytes),
                            color: DS.accentPrimary
                        )
                        .frame(width: 120, height: 120)

                        Spacer()

                        VStack(alignment: .trailing, spacing: AppSpacing.s) {
                            statRow(
                                label: "Total", value: ByteFormatter.bytes(snapshot.memTotalBytes),
                                color: DS.textPrimary)
                            statRow(
                                label: "Used", value: ByteFormatter.bytes(realUsed),
                                color: DS.textSecondary)
                            statRow(
                                label: "Cache", value: ByteFormatter.bytes(cacheBytes),
                                color: DS.warning)
                            statRow(
                                label: "Free", value: ByteFormatter.bytes(freeComponent),
                                color: DS.success)
                        }
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private func statRow(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: AppSpacing.xxs) {
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(color.opacity(0.8))
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(color)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
    }
}

struct DiskDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    let snapshot: OverviewMetrics

    var body: some View {
        ScreenScaffold {
            volumesSection
        }
        .navigationTitle("Disk Detail")
    }

    private var volumesSorted: [DiskVolume] {
        snapshot.volumes.sorted { $0.usagePercent > $1.usagePercent }
    }

    @ViewBuilder
    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Volumes")
            Card {
                VStack(spacing: 0) {
                    ForEach(volumesSorted) { volume in
                        VolumeRow(volume: volume)
                        if volume.id != volumesSorted.last?.id {
                            CardDivider()
                        }
                    }
                }
            }
        }
    }
}

private struct VolumeRow: View {
    let volume: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                Text(volume.mountPoint)
                    .font(DS.rowTitleFont.weight(.semibold))
                if volume.mountPoint == "/" {
                    DSChip(text: "root", style: .tagAccent)
                }
                Spacer()
                Text(String(format: "%.0f%%", volume.usagePercent))
                    .font(DS.metricValueFont)
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usagePercent)
            }

            GeometryReader { geo in
                let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                ZStack(alignment: .leading) {
                    shape
                        .fill(DS.cardFillElevated)
                    shape
                        .fill(tint)
                        .frame(
                            width: max(
                                0, min(geo.size.width * (volume.usagePercent / 100), geo.size.width)
                            ))
                        .animation(DS.valueChange, value: volume.usagePercent)
                }
            }
            .frame(height: 6)

            HStack {
                Text(volume.fsType ?? "unknown")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
                Text(
                    "\(ByteFormatter.bytes(volume.usedBytes)) / \(ByteFormatter.bytes(volume.totalBytes))"
                )
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: volume.usedBytes)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    private var tint: Color {
        switch volume.usagePercent {
        case ..<60: return DS.success
        case ..<80: return DS.warning
        default: return DS.destructive
        }
    }
}

struct ChartRing: View {
    let value: Double
    let total: Double
    let color: Color

    private var fraction: Double {
        guard total > 0, value.isFinite, total.isFinite else { return 0 }
        return min(max(value / total, 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(lineWidth: 12)
                .opacity(0.1)
                .foregroundColor(color)

            Circle()
                .trim(from: 0.0, to: CGFloat(fraction))
                .stroke(style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
                .foregroundColor(color)
                .rotationEffect(Angle(degrees: 270.0))
                .animation(DS.valueChange, value: value)

            VStack {
                Text(String(format: "%.0f%%", fraction * 100))
                    .font(DS.metricValueFont)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: fraction)
            }
        }
    }
}

struct Sparkline: View {
    let data: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let width = size.width.isFinite ? max(0, size.width) : 0
            let height = size.height.isFinite ? max(0, size.height) : 0
            let finiteData = data.filter(\.isFinite)
            guard width > 0, height > 0, finiteData.count > 1 else { return }
            let maxValue = max(finiteData.max() ?? 1, 1)
            var path = Path()
            for (index, value) in finiteData.enumerated() {
                let x = width * CGFloat(index) / CGFloat(max(finiteData.count - 1, 1))
                let y = height - CGFloat(value / maxValue) * height
                if index == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.stroke(path, with: .color(color), lineWidth: 2)
            var fill = path
            fill.addLine(to: CGPoint(x: width, y: height))
            fill.addLine(to: CGPoint(x: 0, y: height))
            fill.closeSubpath()
            context.fill(fill, with: .color(color.opacity(0.12)))
        }
    }
}
