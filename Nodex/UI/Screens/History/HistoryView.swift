//
//  HistoryView.swift
//  Nodex
//
//  Metric history display with charts and export
//

import Foundation
import SwiftUI
import Charts
import NodexCore
import os

// MARK: - History View

struct HistoryView: View {
    @Environment(AppViewModel.self) private var viewModel
    private var metricsStore = MetricsStore.shared
    private let maxChartPoints = 360
    @State private var selectedPeriod: HistoryPeriod = .day
    @State private var showingExport = false
    @State private var exportURL: URL?
    @State private var pendingClearConfirmation: PendingClearHistory?
    
    enum HistoryPeriod: String, CaseIterable {
        case hour = "1h"
        case day = "24h"
        case week = "7d"
        
        var hours: Int {
            switch self {
            case .hour: return 1
            case .day: return 24
            case .week: return 24 * 7
            }
        }
    }
    
    private var filteredRecords: [MetricRecord] {
        metricsStore.records(for: viewModel.hostConfig.id, lastHours: selectedPeriod.hours)
    }

    var body: some View {
        let records = filteredRecords
        let aggregated = aggregatedMetrics(from: records)
        // Missing readings are left out, so the chart shows a gap rather than a zero.
        let cpuData = records.compactMap { record in record.cpuUsage.map { (record.timestamp, $0) } }
        let memoryData = records.compactMap { record in record.memoryUsage.map { (record.timestamp, $0) } }
        let diskData = records.compactMap { record in record.diskUsage.map { (record.timestamp, $0) } }
        let tempData = records.compactMap { record -> (Date, Double)? in
            guard let temp = record.cpuTemperature else { return nil }
            return (record.timestamp, temp)
        }

        ScreenScaffold(
            title: "History",
            subtitle: viewModel.hostConfig.displayName
        ) {
            periodPicker(recordCount: records.count)

            if let agg = aggregated {
                summarySection(agg)
            }

            chartSection(
                title: "CPU Usage",
                data: cpuData,
                color: DS.textSecondary,
                unit: "%"
            )

            chartSection(
                title: "Memory Usage",
                data: memoryData,
                color: DS.success,
                unit: "%"
            )

            chartSection(
                title: "Disk Usage",
                data: diskData,
                color: DS.warning,
                unit: "%"
            )

            if !tempData.isEmpty {
                chartSection(
                    title: "Temperature",
                    data: tempData,
                    color: DS.destructive,
                    unit: "°C"
                )
            }

            dataInfoSection(records: records)
        }
        .animation(DS.springSnappy, value: selectedPeriod)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        exportData()
                    } label: {
                        Label("Export CSV", systemImage: "square.and.arrow.up")
                    }
                    
                    Button(role: .destructive) {
                        requestClearHistory()
                    } label: {
                        Label("Clear History", systemImage: "trash")
                    }
                } label: {
                    Label("History options", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .confirmationDialog(
            pendingClearConfirmation?.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingClearConfirmation != nil },
                set: { if !$0 { pendingClearConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingClearConfirmation
        ) { pending in
            Button(pending.confirmation.confirmLabel, role: .destructive) {
                metricsStore.clearRecords(for: pending.serverID)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
        .onChange(of: viewModel.hostConfig.id) { _, shownID in
            if let pending = pendingClearConfirmation, !pending.isCurrent(shownServerID: shownID) {
                pendingClearConfirmation = nil
            }
        }
        .sheet(isPresented: $showingExport) {
            if let url = exportURL {
                NavigationStack {
                    VStack(spacing: AppSpacing.l) {
                        ShareLink(item: url) {
                            Label("Share CSV", systemImage: "square.and.arrow.up")
                        }
                        .primaryActionButton()
                    }
                    .padding()
                    .navigationTitle("Export")
#if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
#endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) {
                                showingExport = false
                            }
                        }
                    }
                }
            }
        }
    }

    private func periodPicker(recordCount: Int) -> some View {
        DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.rawValue }
            .plainListRow()
    }

    private func aggregatedMetrics(from data: [MetricRecord]) -> MetricsStore.AggregatedMetrics? {
        MetricsAggregation.aggregate(data, period: "\(selectedPeriod.hours)h")
    }
    
    // MARK: - Summary Section
    
    private func summarySection(_ agg: MetricsStore.AggregatedMetrics) -> some View {
        Card(title: "Summary (\(agg.period))") {
            summaryRow(title: "Avg CPU", value: agg.hasCpu ? String(format: "%.1f%%", agg.avgCpu) : "–")
            summaryRow(title: "Max CPU", value: agg.hasCpu ? String(format: "%.1f%%", agg.maxCpu) : "–")
            summaryRow(title: "Avg Memory", value: agg.hasMemory ? String(format: "%.1f%%", agg.avgMemory) : "–")
            summaryRow(title: "Max Memory", value: agg.hasMemory ? String(format: "%.1f%%", agg.maxMemory) : "–")
        }
    }

    private func summaryRow(title: String, value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
    }
    
    // MARK: - Chart Section
    
    private func chartSection(title: String, data: [(Date, Double)], color: Color, unit: String) -> some View {
        let chartData = chartDisplayData(from: data)

        return Card(title: title) {
            LabeledContent("Latest") {
                if let last = data.last(where: { $0.1.isFinite }) {
                    Text(String(format: "%.1f%@", last.1, unit))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: last.1)
                }
            }

            if chartData.isEmpty {
                Text("No data available")
                    .foregroundStyle(DS.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HistoryChart(data: chartData, color: color, unit: unit, title: title)
                    .frame(height: 120)
            }
        }
    }

    private func chartDisplayData(from data: [(Date, Double)]) -> [(Date, Double)] {
        let finiteData = data.filter { $0.1.isFinite }
        guard finiteData.count > maxChartPoints, maxChartPoints > 1 else { return finiteData }

        let step = Double(finiteData.count - 1) / Double(maxChartPoints - 1)
        var sampled: [(Date, Double)] = []
        sampled.reserveCapacity(maxChartPoints)
        var lastIndex = -1

        for point in 0..<maxChartPoints {
            let index = min(finiteData.count - 1, Int((Double(point) * step).rounded()))
            if index != lastIndex {
                sampled.append(finiteData[index])
                lastIndex = index
            }
        }

        return sampled
    }
    
    // MARK: - Data Info
    
    private func dataInfoSection(records: [MetricRecord]) -> some View {
        Card {
            LabeledContent("Data points") {
                Text("\(records.count)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: records.count)
            }
            if let oldest = records.first?.timestamp {
                LabeledContent("Since", value: oldest.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }
    
    // MARK: - Export
    
    /// Clear History only asks; the records are cleared from the confirmation's destructive button.
    private func requestClearHistory() {
        let shown = viewModel.hostConfig
        pendingClearConfirmation = PendingClearHistory(serverID: shown.id, serverName: shown.displayName)
    }

    private func exportData() {
        let since = Calendar.current.date(byAdding: .hour, value: -selectedPeriod.hours, to: Date()) ?? Date()
        let csv = metricsStore.exportCSV(for: viewModel.hostConfig.id, since: since)
        
        let tempDir = FileManager.default.temporaryDirectory
        let sanitizedHostName = viewModel.hostConfig.displayName
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let hostNameComponent = sanitizedHostName.isEmpty ? "server" : sanitizedHostName
        let fileName = "nodex-history-\(hostNameComponent)-\(selectedPeriod.rawValue).csv"
        let fileURL = tempDir.appendingPathComponent(fileName)
        
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try csv.write(to: fileURL, atomically: true, encoding: .utf8)
                }.value
                
                await MainActor.run {
                    exportURL = fileURL
                    showingExport = true
                }
            } catch {
                await MainActor.run {
                    Logger.ui.error("Failed to export CSV: \(error.localizedDescription)")
                }
            }
        }
    }

}

// MARK: - History Chart (Swift Charts)

struct HistoryChart: View {
    let data: [(Date, Double)]
    let color: Color
    var unit: String = "%"
    var title: String = ""

    private struct ChartDataPoint: Identifiable {
        let id: Int
        let date: Date
        let value: Double
        let segment: Int
    }

    private var chartData: [ChartDataPoint] {
        let finite = data.filter { $0.1.isFinite }
        let segments = ChartGapPolicy.segments(for: finite.map(\.0))
        return finite.enumerated().map {
            ChartDataPoint(id: $0.offset, date: $0.element.0, value: $0.element.1, segment: segments[$0.offset])
        }
    }

    var body: some View {
        Chart(chartData) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value),
                series: .value("Segment", point.segment)
            )
            .foregroundStyle(color)
            .interpolationMethod(.catmullRom)
            PointMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value)
            )
            .symbolSize(10)
            .foregroundStyle(color)

        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0f%@", v, unit))
                            .font(DS.metricLabelFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4]))
                    .foregroundStyle(DS.strokeSubtle)
            }
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(date: .omitted, time: .shortened))
                            .font(DS.metricLabelFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) chart with \(data.count) data points")
    }
}
