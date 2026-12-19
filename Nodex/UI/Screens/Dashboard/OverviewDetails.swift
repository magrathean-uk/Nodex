//
//  OverviewDetails.swift
//  Nodex
//

import Charts
import NodexCore
import Observation
import SwiftUI

struct CpuDetailView: View {
    let snapshot: OverviewMetrics
    var history: [ChartSample] = []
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
        Card(title: "Summary") {
            LabeledContent {
                Text(snapshot.cpuIsWaiting ? "Waiting" : String(format: "%.1f%%", snapshot.cpuUsagePercent))
                    .font(DS.metricValueFont)
                    .foregroundStyle(tint(for: snapshot.cpuUsagePercent))
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: snapshot.cpuUsagePercent)
            } label: {
                Text("Total Usage")
            }
            if !history.isEmpty {
                Sparkline(data: history, color: DS.textSecondary)
                    .frame(height: 60)
            }
            loadStat(label: "Load 1m", value: snapshot.load1)
            loadStat(label: "Load 5m", value: snapshot.load5)
            loadStat(label: "Load 15m", value: snapshot.load15)
        }
    }

    private var temperatureSection: some View {
        Card(title: "Temperature") {
            let temp = snapshot.cpuTemperature
            let current = temp?.currentCelsius
            CardRow(
                title: "CPU Temperature",
                leadingIcon: "thermometer.medium",
                leadingIconColor: current.map(tempColor) ?? DS.accentPrimary,
                accessory: {
                    Text(current.map { String(format: "%.1f°C", $0) } ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(current.map(tempColor) ?? DS.textSecondary)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: current ?? 0)
                }
            )
        }
    }

    private var coreSection: some View {
        Card(title: "Per Core") {
            if snapshot.cpuCores.isEmpty {
                Text("Per-core data not reported")
                    .foregroundStyle(DS.textSecondary)
            } else {
                ForEach(snapshot.cpuCores) { core in
                    CoreUsageRow(core: core)
                }
            }
        }
    }

    private func loadStat(label: String, value: Double) -> some View {
        LabeledContent(label) {
            Text(String(format: "%.2f", value))
                .monospacedDigit()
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
        LabeledContent {
            HStack(spacing: AppSpacing.m) {
                Gauge(value: fraction) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(color(for: fraction))
                .accessibilityHidden(true)
                Text(String(format: "%.0f%%", core.usagePercent))
                    .monospacedDigit()
                    .frame(minWidth: 44, alignment: .trailing)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: core.usagePercent)
            }
        } label: {
            Text("Core \(core.id)")
                .monospacedDigit()
        }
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

    /// The shared definition (used = total minus available); nil while the physical total is unknown.
    private var breakdown: MemoryBreakdown? {
        MemoryBreakdown(
            total: snapshot.memTotalBytes,
            available: snapshot.memAvailableBytes,
            free: snapshot.memFreeBytes,
            buffers: snapshot.memBuffersBytes,
            cached: snapshot.memCachedBytes)
    }

    var body: some View {
        ScreenScaffold {
            memorySection
        }
        .navigationTitle("Memory Detail")
    }

    @ViewBuilder
    private var memorySection: some View {
        if let breakdown {
            Card(title: "Memory Usage") {
                Chart(sectors(for: breakdown), id: \.label) { slice in
                    SectorMark(
                        angle: .value("Bytes", slice.bytes),
                        innerRadius: .ratio(0.62),
                        angularInset: 1.5
                    )
                    .foregroundStyle(slice.color)
                    .cornerRadius(3)
                }
                .chartLegend(.hidden)
                .chartBackground { _ in
                    Text(String(format: "%.0f%%", breakdown.usedPercent))
                        .font(DS.metricValueFont)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: breakdown.usedPercent)
                }
                .frame(height: 160)
                .accessibilityLabel("Memory \(String(format: "%.0f", breakdown.usedPercent)) percent used")

                statRow(label: "Total", value: ByteFormatter.bytes(breakdown.totalBytes), color: DS.textSecondary)
                statRow(label: "Used", value: ByteFormatter.bytes(breakdown.usedBytes), color: DS.accentPrimary)
                statRow(label: "Available", value: ByteFormatter.bytes(breakdown.availableBytes), color: DS.success)
            }
            Card(title: "Included in Available") {
                statRow(label: "Reported free", value: ByteFormatter.bytes(breakdown.freeBytes), color: DS.textSecondary)
                statRow(label: "Cache", value: ByteFormatter.bytes(breakdown.cachedBytes), color: DS.warning)
                statRow(label: "Buffers", value: ByteFormatter.bytes(breakdown.buffersBytes), color: DS.warning)
            }
        } else {
            Card(title: "Memory Usage") {
                ContentUnavailableView(
                    "Memory Unavailable",
                    systemImage: "memorychip",
                    description: Text("The server has not reported its physical memory yet."))
            }
        }
    }

    private func sectors(for breakdown: MemoryBreakdown) -> [(label: String, bytes: Double, color: Color)] {
        [
            ("Used", Double(breakdown.usedBytes), DS.accentPrimary),
            ("Available", Double(breakdown.availableBytes), DS.success),
        ]
    }

    private func statRow(label: String, value: String, color: Color) -> some View {
        LabeledContent {
            Text(value)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        } label: {
            Label {
                Text(label)
            } icon: {
                Image(systemName: "circle.fill")
                    .foregroundStyle(color)
                    .imageScale(.small)
            }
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
        Card(title: "Volumes") {
            ForEach(volumesSorted) { volume in
                VolumeRow(volume: volume)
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
                    .font(.headline)
                if volume.mountPoint == "/" {
                    DSChip(text: "root", style: .tagAccent)
                }
                Spacer()
                Text(String(format: "%.0f%%", volume.usagePercent))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: volume.usagePercent)
            }

            ProgressView(value: min(max(volume.usagePercent / 100, 0), 1))
                .tint(tint)
                .animation(DS.valueChange, value: volume.usagePercent)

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
    }

    private var tint: Color {
        switch volume.usagePercent {
        case ..<60: return DS.success
        case ..<80: return DS.warning
        default: return DS.destructive
        }
    }
}

/// A compact CPU trend on a real time axis: linear segments, breaks over missing coverage, 0-100%.
/// The colour is fixed so the current severity does not recolour the whole preceding trend.
struct Sparkline: View {
    let data: [ChartSample]
    let color: Color

    var body: some View {
        let points = ChartSeriesPolicy.plot(data)
        Chart(points) { point in
            AreaMark(x: .value("Time", point.date), y: .value("Usage", point.value),
                     series: .value("Segment", point.segment))
                .foregroundStyle(color.opacity(0.15))
            LineMark(x: .value("Time", point.date), y: .value("Usage", point.value),
                     series: .value("Segment", point.segment))
                .interpolationMethod(.linear)
                .foregroundStyle(color)
            if point.isIsolated {
                PointMark(x: .value("Time", point.date), y: .value("Usage", point.value))
                    .symbolSize(30)
                    .foregroundStyle(color)
            }
        }
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .accessibilityHidden(true)
    }
}
