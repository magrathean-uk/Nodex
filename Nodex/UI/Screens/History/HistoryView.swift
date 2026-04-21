//
//  HistoryView.swift
//  Nodex
//
//  Metric history display with charts and export
//

import Foundation
import SwiftUI
import Charts
import os

// MARK: - History View

struct HistoryView: View {
    @Environment(AppViewModel.self) private var viewModel
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    private var metricsStore = MetricsStore.shared
    @State private var selectedPeriod: HistoryPeriod = .day
    @State private var showingExport = false
    @State private var exportURL: URL?
    @State private var showPaywall = false
    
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
    
    private var aggregated: MetricsStore.AggregatedMetrics? {
        metricsStore.aggregatedMetrics(for: viewModel.hostConfig.id, last: selectedPeriod.hours)
    }

    private var canExportHistory: Bool {
        PremiumFeatureAccessPolicy.isUnlocked(
            .historyExport,
            status: subscriptionManager.status,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked
        )
    }
    
    var body: some View {
        ScreenScaffold(
            title: "History",
            subtitle: "Review metric trends and export captured samples.",
            eyebrow: "Insights"
        ) {
            periodPicker

            if let agg = aggregated {
                summarySection(agg)
            }

            chartSection(
                title: "CPU Usage",
                data: filteredRecords.map { ($0.timestamp, $0.cpuUsage) },
                color: DS.textSecondary,
                unit: "%"
            )

            chartSection(
                title: "Memory Usage",
                data: filteredRecords.map { ($0.timestamp, $0.memoryUsage) },
                color: DS.success,
                unit: "%"
            )

            chartSection(
                title: "Disk Usage",
                data: filteredRecords.map { ($0.timestamp, $0.diskUsage) },
                color: DS.warning,
                unit: "%"
            )

            let tempData = filteredRecords.compactMap { r -> (Date, Double)? in
                guard let temp = r.cpuTemperature else { return nil }
                return (r.timestamp, temp)
            }
            if !tempData.isEmpty {
                chartSection(
                    title: "Temperature",
                    data: tempData,
                    color: DS.destructive,
                    unit: "°C"
                )
            }

            dataInfoSection
        }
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
                            showPaywall = true
                        } label: {
                            Label("Export CSV (Premium)", systemImage: "lock.fill")
                        }
                    }
                    
                    Button(role: .destructive) {
                        metricsStore.clearRecords(for: viewModel.hostConfig.id)
                    } label: {
                        Label("Clear History", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showingExport) {
            if let url = exportURL {
                NavigationStack {
                    VStack(spacing: 16) {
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

    private var periodPicker: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            ScreenHeroHeader(
                title: viewModel.hostConfig.displayName,
                subtitle: "Saved metrics from \(selectedPeriod.rawValue.lowercased()) history."
            ) {
                DSChip(text: "\(filteredRecords.count) points", style: .statusNeutral, icon: "chart.xyaxis.line")
            }

            DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.rawValue }
        }
    }
    
    // MARK: - Summary Section
    
    private func summarySection(_ agg: MetricsStore.AggregatedMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Summary (\(agg.period))")
            Card {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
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
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(DS.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
    
    // MARK: - Chart Section
    
    private func chartSection(title: String, data: [(Date, Double)], color: Color, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: title)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Latest")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                        if let last = data.last {
                            Text(String(format: "%.1f%@", last.1, unit))
                                .font(DS.metricValueFont)
                                .foregroundStyle(DS.textSecondary)
                        }
                    }

                    if data.isEmpty {
                        Text("No data available")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .frame(height: 120)
                            .frame(maxWidth: .infinity)
                    } else {
                        HistoryChart(data: data, color: color, unit: unit, title: title)
                            .frame(height: 120)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }
    
    // MARK: - Data Info
    
    private var dataInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(filteredRecords.count) data points")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
                if let oldest = filteredRecords.first?.timestamp {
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
                            showPaywall = true
                        },
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
            }
        }
    }
    
    // MARK: - Export
    
    private func exportData() {
        guard canExportHistory else {
            showPaywall = true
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
        data.enumerated().map { ChartDataPoint(id: $0.offset, date: $0.element.0, value: $0.element.1) }
    }

    var body: some View {
        Chart(chartData) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value)
            )
            .foregroundStyle(color)
            .interpolationMethod(.catmullRom)

            AreaMark(
                x: .value("Time", point.date),
                y: .value(title.isEmpty ? "Value" : title, point.value)
            )
            .foregroundStyle(color.opacity(0.1))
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
                    .foregroundStyle(DS.divider)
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
