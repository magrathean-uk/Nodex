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
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    private var metricsStore = MetricsStore.shared
    private let maxChartPoints = 360
    @State private var selectedPeriod: HistoryPeriod = .day
    @State private var showingExport = false
    @State private var exportURL: URL?
    @State private var showPaywall = false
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

    private var historyExportGate: PremiumFeatureGateResult {
        PremiumFeatureAccessPolicy.evaluate(
            .historyExport,
            status: subscriptionManager.status,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked
        )
    }

    private var canExportHistory: Bool {
        historyExportGate.isUnlocked
    }
    
    var body: some View {
        let records = filteredRecords
        let aggregated = aggregatedMetrics(from: records)
        let cpuData = records.map { ($0.timestamp, $0.cpuUsage) }
        let memoryData = records.map { ($0.timestamp, $0.memoryUsage) }
        let diskData = records.map { ($0.timestamp, $0.diskUsage) }
        let tempData = records.compactMap { record -> (Date, Double)? in
            guard let temp = record.cpuTemperature else { return nil }
            return (record.timestamp, temp)
        }

        ScreenScaffold(
            title: "History",
            subtitle: "Review metric trends and export captured samples.",
            eyebrow: "Insights"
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
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Menu {
                    if canExportHistory {
                        Button {
                            exportData()
                        } label: {
                            Label("Export CSV", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            presentPaywall(historyExportGate.paywallAction)
                        } label: {
                            Label("Export CSV (Premium)", systemImage: "lock.fill")
                        }
                    }
                    
                    Button(role: .destructive) {
                        requestClearHistory()
                    } label: {
                        Label("Clear History", systemImage: "trash")
                    }
                } label: {
                    Label("History options", systemImage: "ellipsis.circle")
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
                        .buttonStyle(.borderedProminent)

                        Button("Close") {
                            showingExport = false
                        }
                    }
                    .padding()
                    .navigationTitle("Export")
#if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
#endif
                }
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
        }
    }

    private func periodPicker(recordCount: Int) -> some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            ScreenHeroHeader(
                title: viewModel.hostConfig.displayName,
                subtitle: "Saved metrics from \(selectedPeriod.rawValue.lowercased()) history."
            ) {
                DSChip(text: "\(recordCount) points", style: .statusNeutral, icon: "chart.xyaxis.line")
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: recordCount)
            }

            DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.rawValue }
        }
    }

    private func aggregatedMetrics(from data: [MetricRecord]) -> MetricsStore.AggregatedMetrics? {
        guard !data.isEmpty else { return nil }

        let avgCpu = data.map(\.cpuUsage).reduce(0, +) / Double(data.count)
        let maxCpu = data.map(\.cpuUsage).max() ?? 0
        let avgMemory = data.map(\.memoryUsage).reduce(0, +) / Double(data.count)
        let maxMemory = data.map(\.memoryUsage).max() ?? 0
        let avgDisk = data.map(\.diskUsage).reduce(0, +) / Double(data.count)

        let temps = data.compactMap(\.cpuTemperature)
        let avgTemp = temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count)

        return MetricsStore.AggregatedMetrics(
            period: "\(selectedPeriod.hours)h",
            avgCpu: avgCpu,
            maxCpu: maxCpu,
            avgMemory: avgMemory,
            maxMemory: maxMemory,
            avgDisk: avgDisk,
            avgTemperature: avgTemp
        )
    }
    
    // MARK: - Summary Section
    
    private func summarySection(_ agg: MetricsStore.AggregatedMetrics) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Summary (\(agg.period))")
            Card {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: AppSpacing.m) {
                    summaryTile(title: "Avg CPU", value: String(format: "%.1f%%", agg.avgCpu))
                    summaryTile(title: "Max CPU", value: String(format: "%.1f%%", agg.maxCpu))
                    summaryTile(title: "Avg Memory", value: String(format: "%.1f%%", agg.avgMemory))
                    summaryTile(title: "Max Memory", value: String(format: "%.1f%%", agg.maxMemory))
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private func summaryTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(DS.textPrimary)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.s + 2)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
    
    // MARK: - Chart Section
    
    private func chartSection(title: String, data: [(Date, Double)], color: Color, unit: String) -> some View {
        let chartData = chartDisplayData(from: data)

        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: title)
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    HStack {
                        Text("Latest")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                        if let last = data.last(where: { $0.1.isFinite }) {
                            Text(String(format: "%.1f%@", last.1, unit))
                                .font(DS.metricValueFont)
                                .foregroundStyle(DS.textSecondary)
                                .contentTransition(.numericText())
                                .animation(DS.valueChange, value: last.1)
                        }
                    }

                    if chartData.isEmpty {
                        Text("No data available")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .frame(height: 120)
                            .frame(maxWidth: .infinity)
                    } else {
                        HistoryChart(data: chartData, color: color, unit: unit, title: title)
                            .frame(height: 120)
                    }
                }
                .padding(DS.cardPadding)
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                Text("\(records.count) data points")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: records.count)
                Spacer()
                if let oldest = records.first?.timestamp {
                    Text("Since \(oldest.formatted(date: .abbreviated, time: .shortened))")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
            }

            if !canExportHistory {
                Card {
                    CardRow(
                        title: PremiumFeature.historyExport.title,
                        subtitle: PremiumFeature.historyExport.lockedMessage,
                        leadingIcon: "lock.fill",
                        leadingIconColor: DS.warning,
                        action: {
                            presentPaywall(historyExportGate.paywallAction)
                        },
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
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
        guard canExportHistory else {
            presentPaywall(historyExportGate.paywallAction)
            return
        }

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

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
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
    }

    private var chartData: [ChartDataPoint] {
        data.enumerated().compactMap {
            guard $0.element.1.isFinite else { return nil }
            return ChartDataPoint(id: $0.offset, date: $0.element.0, value: $0.element.1)
        }
    }

    var body: some View {
        Chart(chartData) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value)
            )
            .foregroundStyle(color)
            .interpolationMethod(.catmullRom)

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
