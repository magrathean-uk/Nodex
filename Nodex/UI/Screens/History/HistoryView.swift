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
    @State private var selectedPeriod: HistoryPeriod = .day
    @State private var showingExport = false
    @State private var exportState: ExportState = .idle
    @State private var exportTask: Task<Void, Never>?
    @State private var pendingClearConfirmation: PendingClearHistory?
    /// The name of the server whose history could not be cleared.
    @State private var clearFailedFor: String?
    /// The prepared result. It is only shown while its server and range match the picker.
    @State private var dataset: HistoryDataset?
    /// The request whose stored readings could not be read. That is not an empty period.
    @State private var unreadable: HistoryExportRequest?
    /// Moves once a minute so the period window rolls forward without a reading arriving.
    @State private var expiryTick = 0
    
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
    
    /// Changes only for a new reading or clear (revision), the minute tick, or another server or range, so an
    /// unrelated toolbar or sheet change reuses the prepared dataset.
    private var preparationKey: HistoryDatasetKey {
        HistoryDatasetKey(serverID: viewModel.hostConfig.id, hours: selectedPeriod.hours,
                          revision: metricsStore.historyRevision(for: viewModel.hostConfig.id), tick: expiryTick)
    }

    private var shownDataset: HistoryDataset? {
        guard let dataset, dataset.key.isFor(serverID: viewModel.hostConfig.id, hours: selectedPeriod.hours) else { return nil }
        return dataset
    }

    private func prepareDataset(for key: HistoryDatasetKey) async {
        let now = Date()
        let since = now.addingTimeInterval(-Double(key.hours) * 3600)
        // Storage stays on the main actor; the reduction below does not need it.
        guard let observations = metricsStore.historyObservations(for: key.serverID, since: since) else {
            unreadable = HistoryExportRequest(serverID: key.serverID, hours: key.hours)
            return
        }
        unreadable = nil
        let built = await Task.detached(priority: .userInitiated) {
            HistoryDatasetBuilder.build(observations, key: key, now: now)
        }.value
        // A late result for an earlier range, server or revision is dropped.
        guard !Task.isCancelled, key == preparationKey else { return }
        dataset = built
    }

    private var currentRequest: HistoryExportRequest {
        HistoryExportRequest(serverID: viewModel.hostConfig.id, hours: selectedPeriod.hours)
    }

    var body: some View {
        let shown = shownDataset

        ScreenScaffold(
            title: "History",
            subtitle: viewModel.hostConfig.displayName
        ) {
            periodPicker

            if unreadable == currentRequest {
                Card {
                    Text(HistoryPeriodPolicy.unreadableExplanation(serverName: viewModel.hostConfig.displayName))
                        .foregroundStyle(DS.textSecondary)
                    Button("Try Again") { expiryTick += 1 }
                }
            } else if let shown, shown.hasReadings {
                // A series with no readings in this period reserves no chart.
                ForEach(shown.populated, id: \.metric) { item in
                    chartSection(item, color: color(for: item.metric),
                                 periodStart: shown.periodStart, periodEnd: shown.periodEnd)
                }
                dataInfoSection(dataset: shown)
            } else if shown == nil {
                ProgressView()
            } else {
                Card {
                    Text(HistoryPeriodPolicy.emptyExplanation(
                        serverName: viewModel.hostConfig.displayName,
                        hours: selectedPeriod.hours,
                        isRecording: viewModel.connectionState == .connected))
                        .foregroundStyle(DS.textSecondary)
                }
            }
        }
        .toolbarTitleDisplayMode(.inline)
        .task(id: preparationKey) { await prepareDataset(for: preparationKey) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { expiryTick += 1 }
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
                // The prompt only stays open for the server that is shown, so this names the right one.
                let serverName = viewModel.hostConfig.displayName
                if !metricsStore.clearRecords(for: pending.serverID) { clearFailedFor = serverName }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
        .modifier(ClearHistoryFailureAlert(serverName: $clearFailedFor))
        .onChange(of: viewModel.hostConfig.id) { _, shownID in
            if let pending = pendingClearConfirmation, !pending.isCurrent(shownServerID: shownID) {
                pendingClearConfirmation = nil
            }
        }
        .onChange(of: currentRequest) { _, _ in
            // A changed server or period must not leave an earlier file looking like the new export.
            exportTask?.cancel()
            exportState = .idle
            showingExport = false
        }
        .onChange(of: showingExport) { _, isShown in
            // Nobody waits for the file any more, and a later export of this period has the same name.
            if !isShown { exportTask?.cancel() }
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

    private func color(for metric: HistoryMetric) -> Color {
        switch metric {
        case .cpu: DS.textSecondary
        case .memory: DS.success
        case .disk: DS.accentPrimary
        case .temperature: DS.textSecondary
        }
    }

    private var periodPicker: some View {
        DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.label }
            .plainListRow()
    }

    // MARK: - Chart Section

    private func chartSection(_ item: HistorySeriesData, color: Color,
                              periodStart: Date, periodEnd: Date) -> some View {
        let title = item.metric.title
        let unit = item.metric.unit
        let summary = item.summary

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
            HistoryChart(data: item.plot, color: color, unit: unit, title: title,
                         domain: periodStart...periodEnd)
                .frame(height: 120)
        }
    }

    // MARK: - Data Info
    
    private func dataInfoSection(dataset: HistoryDataset) -> some View {
        Card {
            LabeledContent("Data points") {
                Text("\(dataset.count)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: dataset.count)
            }
            if let oldest = dataset.oldest {
                LabeledContent("Since", value: oldest.formatted(date: .abbreviated, time: .shortened))
            }
            if selectedPeriod == .week {
                Text("Readings older than 24 hours are kept as one sample every 5 minutes, plus the highest one when it stood out.")
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)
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
        showingExport = true
        // Every qualifying observation, whatever the charts reduce; only the formatting leaves the main actor.
        guard let observations = metricsStore.historyObservations(for: request.serverID, since: since) else {
            exportState = .failed("The stored readings could not be read.")
            return
        }
        exportState = .preparing
        // The store answers again, so the screen need not wait for its next try.
        if unreadable == request { expiryTick += 1 }

        let sanitizedHostName = viewModel.hostConfig.displayName
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let hostNameComponent = sanitizedHostName.isEmpty ? "server" : sanitizedHostName
        let fileName = "nodex-history-\(hostNameComponent)-\(HistoryPeriodPolicy.shortLabel(hours: request.hours)).csv"

        exportTask?.cancel()
        exportTask = Task {
            let outcome: ExportState
            do {
                let fileURL = try await HistoryExporter.shared.export(
                    observations, named: fileName, serverID: request.serverID)
                outcome = .ready(fileURL, request)
            } catch is CancellationError {
                // Only shown when another window took over: an export given up here is cancelled itself.
                outcome = .failed("Another export of this history was started.")
            } catch {
                Logger.ui.error("Failed to export CSV: \(error.localizedDescription)")
                outcome = .failed(error.localizedDescription)
            }
            guard !Task.isCancelled, request == currentRequest else { return }
            exportState = outcome
        }
    }

}

// MARK: - Clear Failure

private struct ClearHistoryFailureAlert: ViewModifier {
    /// The server whose history could not be cleared; nil while there is nothing to report.
    @Binding var serverName: String?

    func body(content: Content) -> some View {
        content.alert(
            "History not cleared",
            isPresented: Binding(get: { serverName != nil }, set: { if !$0 { serverName = nil } }),
            presenting: serverName
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { name in
            Text("Nodex could not delete the metric history of \(name), so it is still on this device. If storage is almost full, free some space. Then clear the history again.")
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
