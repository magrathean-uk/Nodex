//
//  MetricsStore.swift
//  Nodex
//
//  Local storage for historical metrics using SwiftData
//

import Foundation
import SwiftUI
import Combine
import SwiftData

// MARK: - Historical Metric Record

struct MetricRecord: Codable, Identifiable {
    let id: UUID
    let serverId: UUID
    let timestamp: Date
    let cpuUsage: Double
    let memoryUsage: Double
    let diskUsage: Double
    let cpuTemperature: Double?
    let networkRxBytes: Int64
    let networkTxBytes: Int64
    
    init(
        id: UUID = UUID(),
        serverId: UUID,
        timestamp: Date = Date(),
        cpuUsage: Double,
        memoryUsage: Double,
        diskUsage: Double,
        cpuTemperature: Double? = nil,
        networkRxBytes: Int64 = 0,
        networkTxBytes: Int64 = 0
    ) {
        self.id = id
        self.serverId = serverId
        self.timestamp = timestamp
        self.cpuUsage = cpuUsage
        self.memoryUsage = memoryUsage
        self.diskUsage = diskUsage
        self.cpuTemperature = cpuTemperature
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
    }
}

// MARK: - Metrics Store

@Observable @MainActor
final class MetricsStore {
    static let shared = MetricsStore()
    
    private var recordsByServer: [UUID: [MetricRecord]] = [:]
    
    private let storageKey = "com.nodex.metrics.history"
    private let maxRecordsPerServer = 2880 // ~24 hours at 30 second intervals or ~7 days at 5 min intervals
    private var saveTask: Task<Void, Never>?
    private var modelContext: ModelContext?
    private var latestRecord: MetricRecord?
    
    private init() {
        loadRecords()
    }
    
    // MARK: - Add Records
    
    func addRecord(_ record: MetricRecord) {
        var bucket = recordsByServer[record.serverId] ?? []
        bucket.append(record)
        if bucket.count > maxRecordsPerServer {
            let excess = bucket.count - maxRecordsPerServer
            bucket.removeFirst(excess)
        }
        recordsByServer[record.serverId] = bucket
        latestRecord = record
        
        // Debounce save
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000) // 5 seconds
            if !Task.isCancelled {
                saveRecords()
            }
        }
    }
    
    func addRecord(
        serverId: UUID,
        cpu: Double,
        memory: Double,
        disk: Double,
        temperature: Double? = nil,
        networkRx: Int64 = 0,
        networkTx: Int64 = 0
    ) {
        let record = MetricRecord(
            serverId: serverId,
            cpuUsage: cpu,
            memoryUsage: memory,
            diskUsage: disk,
            cpuTemperature: temperature,
            networkRxBytes: networkRx,
            networkTxBytes: networkTx
        )
        addRecord(record)
    }
    
    // MARK: - Query Records
    
    func records(for serverId: UUID, since date: Date) -> [MetricRecord] {
        guard let bucket = recordsByServer[serverId] else { return [] }
        return bucket.filter { $0.timestamp >= date }
    }

    func latestRecord(for serverId: UUID) -> MetricRecord? {
        recordsByServer[serverId]?.last
    }

    func latestRecords(for serverIDs: [UUID]) -> [MetricRecord] {
        serverIDs.compactMap { recordsByServer[$0]?.last }
    }
    
    func records(for serverId: UUID, lastHours hours: Int) -> [MetricRecord] {
        let since = Calendar.current.date(byAdding: .hour, value: -hours, to: Date()) ?? Date()
        return records(for: serverId, since: since)
    }
    
    func records(for serverId: UUID, lastDays days: Int) -> [MetricRecord] {
        let since = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        return records(for: serverId, since: since)
    }
    
    // MARK: - Aggregated Data
    
    struct AggregatedMetrics {
        let period: String
        let avgCpu: Double
        let maxCpu: Double
        let avgMemory: Double
        let maxMemory: Double
        let avgDisk: Double
        let avgTemperature: Double?
    }
    
    func aggregatedMetrics(for serverId: UUID, last hours: Int) -> AggregatedMetrics? {
        let data = records(for: serverId, lastHours: hours)
        guard !data.isEmpty else { return nil }
        
        let avgCpu = data.map(\.cpuUsage).reduce(0, +) / Double(data.count)
        let maxCpu = data.map(\.cpuUsage).max() ?? 0
        let avgMemory = data.map(\.memoryUsage).reduce(0, +) / Double(data.count)
        let maxMemory = data.map(\.memoryUsage).max() ?? 0
        let avgDisk = data.map(\.diskUsage).reduce(0, +) / Double(data.count)
        
        let temps = data.compactMap(\.cpuTemperature)
        let avgTemp = temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count)
        
        return AggregatedMetrics(
            period: "\(hours)h",
            avgCpu: avgCpu,
            maxCpu: maxCpu,
            avgMemory: avgMemory,
            maxMemory: maxMemory,
            avgDisk: avgDisk,
            avgTemperature: avgTemp
        )
    }
    
    // MARK: - Export
    
    func exportCSV(for serverId: UUID, since date: Date) -> String {
        let data = records(for: serverId, since: date)
        var csv = "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx\n"
        
        let formatter = ISO8601DateFormatter()
        
        for record in data {
            csv += "\(formatter.string(from: record.timestamp)),"
            csv += "\(String(format: "%.1f", record.cpuUsage)),"
            csv += "\(String(format: "%.1f", record.memoryUsage)),"
            csv += "\(String(format: "%.1f", record.diskUsage)),"
            csv += "\(record.cpuTemperature.map { String(format: "%.1f", $0) } ?? ""),"
            csv += "\(record.networkRxBytes),"
            csv += "\(record.networkTxBytes)\n"
        }
        
        return csv
    }
    
    // MARK: - Cleanup
    
    func clearRecords(for serverId: UUID) {
        recordsByServer.removeValue(forKey: serverId)
        saveRecords()
    }
    
    func clearAllRecords() {
        recordsByServer.removeAll()
        saveRecords()
    }

    func resetAll() {
        saveTask?.cancel()
        recordsByServer.removeAll()
        latestRecord = nil

        if let context = modelContext {
            let descriptor = FetchDescriptor<MetricRecordData>()
            if let existing = try? context.fetch(descriptor) {
                for record in existing {
                    context.delete(record)
                }
                try? context.save()
            }
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }
    
    // MARK: - Persistence
    
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        loadRecords()
    }
    
    private func saveRecords() {
        guard let context = modelContext else {
            // Fallback to UserDefaults
            let flattened = recordsByServer.values.flatMap { $0 }.sorted { $0.timestamp < $1.timestamp }
            if let encoded = try? JSONEncoder().encode(flattened) {
                UserDefaults.standard.set(encoded, forKey: storageKey)
            }
            return
        }
        
        // Insert only the latest record to SwiftData
        guard let latest = latestRecord else { return }
        let record = MetricRecordData(from: latest)
        context.insert(record)
        
        // Trim old records in SwiftData
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let descriptor = FetchDescriptor<MetricRecordData>(
            predicate: #Predicate { $0.timestamp < cutoff }
        )
        if let old = try? context.fetch(descriptor) {
            for r in old {
                context.delete(r)
            }
        }
        
        try? context.save()
    }
    
    private func loadRecords() {
        guard let context = modelContext else {
            // Fallback to UserDefaults
            if let data = UserDefaults.standard.data(forKey: storageKey),
               let decoded = try? JSONDecoder().decode([MetricRecord].self, from: data) {
                var grouped: [UUID: [MetricRecord]] = [:]
                for record in decoded {
                    grouped[record.serverId, default: []].append(record)
                }
                for (serverId, list) in grouped {
                    let sorted = list.sorted { $0.timestamp < $1.timestamp }
                    if sorted.count > maxRecordsPerServer {
                        grouped[serverId] = Array(sorted.suffix(maxRecordsPerServer))
                    } else {
                        grouped[serverId] = sorted
                    }
                }
                recordsByServer = grouped
            }
            return
        }
        
        var descriptor = FetchDescriptor<MetricRecordData>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = maxRecordsPerServer * 4
        
        if let data = try? context.fetch(descriptor) {
            var grouped: [UUID: [MetricRecord]] = [:]
            for entry in data {
                let record = entry.toMetricRecord()
                grouped[record.serverId, default: []].append(record)
            }
            for (serverId, list) in grouped {
                let sorted = list.sorted { $0.timestamp < $1.timestamp }
                if sorted.count > maxRecordsPerServer {
                    grouped[serverId] = Array(sorted.suffix(maxRecordsPerServer))
                } else {
                    grouped[serverId] = sorted
                }
            }
            recordsByServer = grouped
        }
    }
}

// MARK: - History View

struct HistoryView: View {
    @Environment(AppViewModel.self) private var viewModel
    private var metricsStore = MetricsStore.shared
    @State private var selectedPeriod: HistoryPeriod = .day
    @State private var showingExport = false
    @State private var exportURL: URL?
    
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
    
    var body: some View {
        ScreenScaffold {
            periodPicker

            if let agg = aggregated {
                summarySection(agg)
            }

            chartSection(
                title: "CPU Usage",
                data: filteredRecords.map { ($0.timestamp, $0.cpuUsage) },
                color: DS.accent,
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
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Menu {
                    Button {
                        exportData()
                    } label: {
                        Label("Export CSV", systemImage: "square.and.arrow.up")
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
    }

    private var periodPicker: some View {
        DSSegmentedControl(selection: $selectedPeriod, options: HistoryPeriod.allCases) { $0.rawValue }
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
                        HistoryChart(data: data, color: color)
                            .frame(height: 120)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }
    
    // MARK: - Data Info
    
    private var dataInfoSection: some View {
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
    }
    
    // MARK: - Export
    
    private func exportData() {
        let since = Calendar.current.date(byAdding: .hour, value: -selectedPeriod.hours, to: Date()) ?? Date()
        let csv = metricsStore.exportCSV(for: viewModel.hostConfig.id, since: since)
        
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = "nodex-history-\(viewModel.hostConfig.displayName)-\(selectedPeriod.rawValue).csv"
        let fileURL = tempDir.appendingPathComponent(fileName)
        
        do {
            try csv.write(to: fileURL, atomically: true, encoding: .utf8)
            exportURL = fileURL
            showingExport = true
        } catch {
            debugPrint("Failed to export CSV: \(error.localizedDescription)")
        }
    }
}

// MARK: - History Chart

struct HistoryChart: View {
    let data: [(Date, Double)]
    let color: Color
    
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            
            Canvas { context, size in
                guard data.count > 1 else { return }
                
                let minVal = data.map(\.1).min() ?? 0
                let maxVal = max(data.map(\.1).max() ?? 100, minVal + 1)
                let range = maxVal - minVal
                
                var path = Path()
                
                for (index, point) in data.enumerated() {
                    let x = width * CGFloat(index) / CGFloat(data.count - 1)
                    let normalizedY = (point.1 - minVal) / range
                    let y = height - (CGFloat(normalizedY) * height)
                    
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                
                context.stroke(path, with: .color(color), lineWidth: 2)
                
                // Fill
                var fillPath = path
                fillPath.addLine(to: CGPoint(x: width, y: height))
                fillPath.addLine(to: CGPoint(x: 0, y: height))
                fillPath.closeSubpath()
                context.fill(fillPath, with: .color(color.opacity(0.1)))
            }
        }
    }
}
