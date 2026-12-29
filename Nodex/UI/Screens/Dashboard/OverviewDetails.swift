//
//  OverviewDetails.swift
//  Nodex
//

import Charts
import NodexCore
import Observation
import SwiftUI

// MARK: - Reading age

/// The words for a reading that is older than its poll should have left it.
enum ReadingAge {
    static func measured(at date: Date) -> String {
        // Dated under a wrong clock: "in 2 hours" would be no age.
        if ClockPolicy.isAhead(date, of: .now) { return "Measured at an unknown time" }
        return "Measured \(date.formatted(.relative(presentation: .named)))"
    }

    /// For a reading of the slow poll (volumes, temperature); nil while it is current.
    static func note(observedAt: Date?, now: Date) -> String? {
        guard let observedAt, MetricReadingPolicy.isStale(observedAt: observedAt, now: now) else { return nil }
        return measured(at: observedAt)
    }
}

extension AppViewModel {
    /// A CPU, memory or swap reading with the age of the last core poll.
    func agedCoreReading(_ reading: ReadingDisplay, now: Date) -> ReadingDisplay {
        MetricReadingPolicy.aged(
            reading, observedAt: lastUpdated, now: now, pollInterval: configuredPollInterval)
    }

    /// What stands in the place of a reading that has not arrived.
    var pendingReadingText: String {
        MonitoringContextPolicy.pendingReadingText(kind: monitoringConnectionKind)
    }
}

// MARK: - Inspection

/// The way from a reading to the inspection tool that explains it. The tool runs as it opens: the tap asked for it.
struct InspectionLink: View {
    let kind: MonitorToolKind
    var processSort: NodexCore.ProcessSort = .cpu

    var body: some View {
        NavigationLink {
            InspectionScreen(kind: kind, processSort: processSort)
        } label: {
            CardRow(
                title: kind.title, subtitle: kind.subtitle, leadingIcon: kind.icon, leadingIconColor: DS.textSecondary)
        }
    }
}

private struct InspectionScreen: View {
    @Environment(AppViewModel.self) private var viewModel
    let kind: MonitorToolKind
    let processSort: NodexCore.ProcessSort

    var body: some View {
        MonitorToolView(
            kind: kind, settings: SettingsState(viewModel: viewModel),
            autoRunServerID: viewModel.connectionState == .connected ? viewModel.selectedServerID : nil,
            initialProcessSort: processSort)
    }
}

/// Moves a screen's idea of "now" with each poll and every 15 seconds between polls. Without it a screen whose
/// server stopped answering would never be drawn again and would keep its last reading looking current.
private struct ReadingClockModifier: ViewModifier {
    @Environment(AppViewModel.self) private var viewModel
    @Binding var now: Date

    func body(content: Content) -> some View {
        content.task(id: viewModel.lastUpdated) {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

extension View {
    func readingClock(_ now: Binding<Date>) -> some View {
        modifier(ReadingClockModifier(now: now))
    }
}

// MARK: - CPU

struct CpuDetailView: View {
    let snapshot: OverviewMetrics
    var history: [ChartSample] = []
    @Environment(AppViewModel.self) private var viewModel
    @State private var now = Date()

    private var usage: ReadingDisplay {
        viewModel.agedCoreReading(
            MetricReadingPolicy.cpu(percent: snapshot.cpuUsagePercent, isWaiting: snapshot.cpuIsWaiting), now: now)
    }

    /// Only a current reading takes a condition colour.
    private var isCurrent: Bool {
        if case .value = usage { return true }
        return false
    }

    var body: some View {
        ScreenScaffold {
            summarySection
            if snapshot.cpuTemperature != nil {
                temperatureSection
            }
            Card { InspectionLink(kind: .processes, processSort: .cpu) }
            coreSection
        }
        .monitoringTitle("CPU Detail")
        .toolbarTitleDisplayMode(.inline)
        .readingClock($now)
    }

    private var summarySection: some View {
        Card(title: "Summary") {
            LabeledContent {
                Text(usageText)
                    .font(DS.metricValueFont)
                    .foregroundStyle(usageTint)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: snapshot.cpuUsagePercent)
            } label: {
                Text("Total Usage")
            }
            if !history.isEmpty {
                Sparkline(
                    data: history, color: DS.textSecondary,
                    maxGap: ChartGapPolicy.liveMaxGap(pollInterval: viewModel.configuredPollInterval))
                    .frame(height: 60)
            }
            loadStat(label: "Load 1m", value: snapshot.load1)
            loadStat(label: "Load 5m", value: snapshot.load5)
            loadStat(label: "Load 15m", value: snapshot.load15)
        }
    }

    private var temperatureSection: some View {
        Card(title: "Temperature") {
            let current = snapshot.cpuTemperature?.currentCelsius
            let age = ReadingAge.note(observedAt: snapshot.cpuTemperature?.observedAt, now: now)
            let tint = age == nil ? current.map(tempColor) : nil
            CardRow(
                title: "CPU Temperature",
                subtitle: age,
                leadingIcon: "thermometer.medium",
                leadingIconColor: tint ?? DS.textSecondary,
                accessory: {
                    Text(current.map { String(format: "%.1f°C", $0) } ?? "Unknown")
                        .monospacedDigit()
                        .foregroundStyle(tint ?? DS.textSecondary)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: current ?? 0)
                }
            )
        }
    }

    private var coreSection: some View {
        Card(title: "Per Core") {
            if snapshot.cpuCores.isEmpty {
                Text(snapshot.cpuIsWaiting ? viewModel.pendingReadingText : "Per-core data not reported")
                    .foregroundStyle(DS.textSecondary)
            } else {
                ForEach(snapshot.cpuCores) { core in
                    CoreUsageRow(core: core, isCurrent: isCurrent)
                }
            }
        }
    }

    private func loadStat(label: String, value: Double?) -> some View {
        LabeledContent(label) {
            Text(value.map { String(format: "%.2f", $0) } ?? (snapshot.cpuIsWaiting ? viewModel.pendingReadingText : "Unavailable"))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
    }

    private var usageText: String {
        switch usage {
        case .value(let percent), .stale(let percent, _): String(format: "%.1f%%", percent)
        case .waiting: viewModel.pendingReadingText
        case .unavailable, .absent: "Unavailable"
        }
    }

    private var usageTint: Color {
        guard case .value(let percent) = usage else { return DS.textSecondary }
        return MetricSeverityPolicy.percent(percent).color
    }

    private func tempColor(_ temp: Double) -> Color {
        MetricSeverityPolicy.temperature(temp).color
    }
}

private struct CoreUsageRow: View {
    let core: CpuCoreLoad
    let isCurrent: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: AppSpacing.m) {
                Gauge(value: fraction) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(isCurrent ? color(for: fraction) : DS.textSecondary)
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
        MetricSeverityPolicy.percent(fraction * 100).color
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
            Card { InspectionLink(kind: .processes, processSort: .memory) }
        }
        .monitoringTitle("Memory Detail")
        .toolbarTitleDisplayMode(.inline)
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
    let snapshot: OverviewMetrics
    @State private var now = Date()

    var body: some View {
        ScreenScaffold {
            VolumesCard(
                title: "Volumes", volumes: volumesSorted, observedAt: snapshot.volumesObservedAt,
                isIncomplete: snapshot.volumesIncomplete, now: now)
            Card { InspectionLink(kind: .storage) }
        }
        .monitoringTitle("Disk Detail")
        .toolbarTitleDisplayMode(.inline)
        .readingClock($now)
    }

    private var volumesSorted: [DiskVolume] {
        snapshot.volumes.sorted { ($0.usagePercent ?? -1) > ($1.usagePercent ?? -1) }
    }
}

/// A compact CPU trend on a real time axis: linear segments, breaks over missing coverage, 0-100%.
/// The colour is fixed so the current severity does not recolour the whole preceding trend.
struct Sparkline: View {
    let data: [ChartSample]
    let color: Color
    /// A longer time without a sample breaks the line.
    let maxGap: TimeInterval

    var body: some View {
        let points = ChartSeriesPolicy.plot(data, maxGap: maxGap)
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
