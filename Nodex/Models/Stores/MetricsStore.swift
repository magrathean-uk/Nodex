//
//  MetricsStore.swift
//  Nodex
//
//  Local storage for historical metrics using SwiftData
//

import Foundation
import SwiftUI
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
    private var loadedServers: Set<UUID> = []
    
    private let storageKey = "com.nodex.metrics.history"
    private let maxRecordsPerServer = 2880 // ~24 hours at 30 second intervals or ~7 days at 5 min intervals
    private var saveTask: Task<Void, Never>?
    private var modelContext: ModelContext?
    private var pendingRecords: [UUID: MetricRecord] = [:]
    
    private init() {}
    
    // MARK: - Add Records
    
    func addRecord(_ record: MetricRecord) {
        ensureLoaded(record.serverId)
        var bucket = recordsByServer[record.serverId] ?? []
        bucket.append(record)
        if bucket.count > maxRecordsPerServer {
            let excess = bucket.count - maxRecordsPerServer
            bucket.removeFirst(excess)
        }
        recordsByServer[record.serverId] = bucket
        loadedServers.insert(record.serverId)
        pendingRecords[record.id] = record
        
        scheduleSave()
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
        ensureLoaded(serverId)
        guard let bucket = recordsByServer[serverId] else { return [] }
        return bucket.filter { $0.timestamp >= date }
    }

    func latestRecord(for serverId: UUID) -> MetricRecord? {
        ensureLoaded(serverId)
        return recordsByServer[serverId]?.last
    }

    func latestRecords(for serverIDs: [UUID]) -> [MetricRecord] {
        serverIDs.compactMap { id in
            ensureLoaded(id)
            return recordsByServer[id]?.last
        }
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
        let header = "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx"
        
        let formatter = ISO8601DateFormatter()
        
        let rows = data.map { record -> String in
            let timestamp = formatter.string(from: record.timestamp)
            let cpuUsage = String(format: "%.1f", record.cpuUsage)
            let memoryUsage = String(format: "%.1f", record.memoryUsage)
            let diskUsage = String(format: "%.1f", record.diskUsage)
            let temperature = record.cpuTemperature.map { String(format: "%.1f", $0) } ?? ""
            let networkRx = "\(record.networkRxBytes)"
            let networkTx = "\(record.networkTxBytes)"
            return "\(timestamp),\(cpuUsage),\(memoryUsage),\(diskUsage),\(temperature),\(networkRx),\(networkTx)"
        }
        
        return ([header] + rows).joined(separator: "\n") + "\n"
    }
    
    // MARK: - Cleanup
    
    func clearRecords(for serverId: UUID) {
        saveTask?.cancel()
        saveTask = nil
        recordsByServer.removeValue(forKey: serverId)
        loadedServers.remove(serverId)
        pendingRecords = pendingRecords.filter { $0.value.serverId != serverId }
        if let context = modelContext {
            let serverIdValue = serverId
            do {
                try context.delete(
                    model: MetricRecordData.self,
                    where: #Predicate { $0.serverId == serverIdValue }
                )
                try context.save()
            } catch {
                context.rollback()
            }
        } else {
            rewriteFallbackStore(excludingServerID: serverId)
        }
        if !pendingRecords.isEmpty {
            scheduleSave()
        }
    }
    
    func clearAllRecords() {
        saveTask?.cancel()
        saveTask = nil
        recordsByServer.removeAll()
        loadedServers.removeAll()
        pendingRecords.removeAll()
        if let context = modelContext {
            // C1: bulk delete via SQL — avoids materializing every row.
            // Previously: fetch-all + loop-delete (O(N) memory for O(N) rows).
            // Now: O(1) memory, single SQL DELETE under SwiftData.
            try? context.delete(model: MetricRecordData.self)
            try? context.save()
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }

    func resetAll() {
        saveTask?.cancel()
        saveTask = nil
        recordsByServer.removeAll()
        loadedServers.removeAll()
        pendingRecords.removeAll()

        if let context = modelContext {
            // C1: same bulk-delete optimization as `clearAllRecords`.
            try? context.delete(model: MetricRecordData.self)
            try? context.save()
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }
    
    // MARK: - Persistence

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveTask = nil
            self?.saveRecords()
        }
    }
    
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        loadedServers.removeAll()
        recordsByServer.removeAll()
    }
    
    private func saveRecords() {
        guard let context = modelContext else {
            let cached = recordsByServer.values.flatMap { $0 }
            let persisted = (UserDefaults.standard.data(forKey: storageKey))
                .flatMap { try? JSONDecoder().decode([MetricRecord].self, from: $0) }
                ?? []
            let unloaded = persisted.filter { !loadedServers.contains($0.serverId) }
            let merged = (unloaded + cached).sorted { $0.timestamp < $1.timestamp }
            if let encoded = try? JSONEncoder().encode(merged) {
                UserDefaults.standard.set(encoded, forKey: storageKey)
                pendingRecords.removeAll()
            }
            return
        }
        
        guard !pendingRecords.isEmpty else { return }
        let recordsToPersist = pendingRecords.values
        for record in recordsToPersist {
            context.insert(MetricRecordData(from: record))
        }
        
        // Trim old records in SwiftData. C1: bulk delete by predicate
        // instead of fetch + loop-delete. The predicate matches the new
        // `[\.timestamp]` index added in C5 (commit 9925b04), so the
        // delete is index-driven SQL with O(1) Swift-side memory.
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        try? context.delete(
            model: MetricRecordData.self,
            where: #Predicate { $0.timestamp < cutoff }
        )

        do {
            try context.save()
            pendingRecords.removeAll()
        } catch {
            context.rollback()
        }
    }
    
    private func rewriteFallbackStore(excludingServerID serverId: UUID?) {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([MetricRecord].self, from: data) else {
            if serverId == nil {
                UserDefaults.standard.removeObject(forKey: storageKey)
            }
            return
        }

        let filtered = decoded.filter { record in
            guard let serverId else { return false }
            return record.serverId != serverId
        }

        if filtered.isEmpty {
            UserDefaults.standard.removeObject(forKey: storageKey)
        } else if let encoded = try? JSONEncoder().encode(filtered) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    private func ensureLoaded(_ serverId: UUID) {
        guard !loadedServers.contains(serverId) else { return }
        loadedServers.insert(serverId)
        
        guard let context = modelContext else {
            if let data = UserDefaults.standard.data(forKey: storageKey),
               let decoded = try? JSONDecoder().decode([MetricRecord].self, from: data) {
                let filtered = decoded.filter { $0.serverId == serverId }
                    .sorted { $0.timestamp < $1.timestamp }
                    .suffix(maxRecordsPerServer)
                recordsByServer[serverId] = Array(filtered)
            }
            return
        }
        
        let serverIdValue = serverId
        var descriptor = FetchDescriptor<MetricRecordData>(
            predicate: #Predicate { $0.serverId == serverIdValue },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = maxRecordsPerServer
        
        if let data = try? context.fetch(descriptor) {
            recordsByServer[serverId] = data.reversed().map { $0.toMetricRecord() }
        }
    }
}
