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
    @State private var exportState: ExportState = .idle
    @State private var pendingClearConfirmation: PendingClearHistory?
    
    enum ExportState {
        case idle
        case preparing
        case ready(URL, HistoryExportRequest)
        case failed(String)
    }

    enum HistoryPeriod: String, CaseIterable {
        case hour = "1h"
        case day = "24h"
        case week = "7d"

        /// Same wording as everywhere else for hour, day and week.
        var label: String { HistoryPeriodPolicy.shortLabel(hours: hours) }
        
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

    private var currentRequest: HistoryExportRequest {
        HistoryExportRequest(serverID: viewModel.hostConfig.id, hours: selectedPeriod.hours)
    }

    var body: some View {
        let records = filteredRecords
        let periodEnd = Date()
        let periodStart = periodEnd.addingTimeInterval(-Double(selectedPeriod.hours) * 3600)
        // Missing readings are left out, so the chart shows a gap rather than a zero.
        let cpuData = samples(records) { $0.cpuUsage }
        let memoryData = samples(records) { $0.memoryUsage }
        let diskData = samples(records) { $0.diskUsage }
        let tempData = samples(records) { $0.cpuTemperature }
        let series: [(String, [ChartSample], Color, String)] = [
            ("CPU Usage", cpuData, DS.textSecondary, "%"),
            ("Memory Usage", memoryData, DS.success, "%"),
            ("Disk Usage", diskData, DS.warning, "%"),
            ("Temperature", tempData, DS.destructive, "°C"),
        ]

        ScreenScaffold(
            title: "History",
            subtitle: viewModel.hostConfig.displayName
        ) {
            periodPicker(recordCount: records.count)

            if series.allSatisfy({ $0.1.isEmpty }) {
                Card {
                    Text(HistoryPeriodPolicy.emptyExplanation(
                        serverName: viewModel.hostConfig.displayName,
                        hours: selectedPeriod.hours,
                        isRecording: viewModel.connectionState == .connected))
                        .foregroundStyle(DS.textSecondary)
                }
            } else {
                // A series with no readings in this period reserves no chart.
                ForEach(series.indices, id: \.self) { index in
                    let item = series[index]
                    if !item.1.isEmpty {
                        chartSection(title: item.0, data: item.1, color: item.2, unit: item.3,
                                     periodStart: periodStart, periodEnd: periodEnd)
                    }
                }
                dataInfoSection(records: records)
            }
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
        .onChange(of: currentRequest) { _, _ in
            // A changed server or period must not leave an earlier file looking like the new export.
            exportState = .idle
            showingExport = false
        }
        .sheet(isPresented: $showingExport) {
            NavigationStack {
                VStack(spacing: AppSpacing.l) {
                    switch exportState {
                    case .idle, .preparing:
                        ProgressView("Preparing CSV")
                    case .ready(let url, let request):
                        Text("CSV for \(viewModel.hostConfig.displayName), \(HistoryPeriodPolicy.shortLabel(hours: request.hours)), is ready.")
                            .foregroundStyle(DS.textSecondary)
                        ShareLink(item: url) {
                            Label("Share CSV", systemImage: "square.and.arrow.up")
                        }
                        .primaryActionButton()
                    case .failed(let message):
                        Text("Could not prepare the CSV. \(message)")
                            .foregroundStyle(DS.textSecondary)
                        Button("Try Again") { exportData() }
                            .primaryActionButton()
                    }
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

    private func samples(_ records: [MetricRecord], _ pick: (MetricRecord) -> Double?) -> [ChartSample] {
        records.compactMap { record in pick(record).map { ChartSample(date: record.timestamp, value: $0) } }
    }

    private func periodPicker(recordCount: Int) -> some View {
        DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.label }
            .plainListRow()
    }

    // MARK: - Chart Section

    private func chartSection(title: String, data: [ChartSample], color: Color, unit: String,
                              periodStart: Date, periodEnd: Date) -> some View {
        let plot = ChartSeriesPolicy.plot(data, budget: maxChartPoints)
        let summary = HistorySeriesSummary(data)

        return Card(title: title) {
            if let summary {
                LabeledContent("Latest") {
                    Text(String(format: "%.1f%@", summary.latest.value, unit))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: summary.latest.value)
                }
                if summary.isOlder(than: periodEnd) {
                    LabeledContent("Last reading",
                                   value: summary.latest.date.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Average / peak") {
                    Text(String(format: "%.1f%@ / %.1f%@", summary.average, unit, summary.peak, unit))
                        .monospacedDigit()
                }
            }
            HistoryChart(data: plot, color: color, unit: unit, title: title,
                         domain: periodStart...periodEnd)
                .frame(height: 120)
        }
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
        let request = currentRequest
        let since = Calendar.current.date(byAdding: .hour, value: -request.hours, to: Date()) ?? Date()
        let csv = metricsStore.exportCSV(for: request.serverID, since: since)
        exportState = .preparing
        showingExport = true

        let sanitizedHostName = viewModel.hostConfig.displayName
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let hostNameComponent = sanitizedHostName.isEmpty ? "server" : sanitizedHostName
        let fileName = "nodex-history-\(hostNameComponent)-\(HistoryPeriodPolicy.shortLabel(hours: request.hours)).csv"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try csv.write(to: fileURL, atomically: true, encoding: .utf8)
                }.value
                await MainActor.run {
                    guard request == currentRequest else { return }
                    exportState = .ready(fileURL, request)
                }
            } catch {
                await MainActor.run {
                    Logger.ui.error("Failed to export CSV: \(error.localizedDescription)")
                    guard request == currentRequest else { return }
                    exportState = .failed(error.localizedDescription)
                }
            }
        }
    }

}

// MARK: - History Chart (Swift Charts)

struct HistoryChart: View {
    let data: [ChartPlotPoint]
    let color: Color
    var unit: String = "%"
    var title: String = ""
    let domain: ClosedRange<Date>
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var yDomain: ClosedRange<Double> {
        if unit == "%" { return 0...100 }
        let values = data.map(\.value)
        let low = (values.min() ?? 0).rounded(.down) - 2
        let high = (values.max() ?? 0).rounded(.up) + 2
        return low...high
    }

    var body: some View {
        let showsDate = ChartTimeAxisPolicy.includesDate(start: domain.lowerBound, end: domain.upperBound)
        let ticks = ChartTimeAxisPolicy.tickCount(width: sizeClass == .compact ? 260 : 560, includesDate: showsDate)
        Chart(data) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value),
                series: .value("Segment", point.segment)
            )
            .interpolationMethod(.linear)
            .foregroundStyle(color)
            if point.isIsolated || point.id == data.last?.id {
                PointMark(
                    x: .value("Time", point.date),
                    y: .value(title.isEmpty ? "Value" : title, point.value)
                )
                .symbolSize(point.isIsolated ? 40 : 16)
                .foregroundStyle(color)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain)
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
            AxisMarks(values: .automatic(desiredCount: ticks)) { value in
                AxisValueLabel(collisionResolution: .greedy) {
                    if let date = value.as(Date.self) {
                        Text(showsDate
                             ? date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
                             : date.formatted(date: .omitted, time: .shortened))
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
