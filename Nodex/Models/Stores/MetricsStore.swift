//
//  MetricsStore.swift
//  Nodex
//
//  Local storage for historical metrics using SwiftData
//

import Foundation
import NodexCore
import SwiftUI
import SwiftData
import os

// MARK: - Historical Metric Record

struct MetricRecord: Codable, Identifiable {
    let id: UUID
    let serverId: UUID
    let timestamp: Date
    /// nil means the field was not measured for this sample (a gap), never a zero reading.
    let cpuUsage: Double?
    let memoryUsage: Double?
    let diskUsage: Double?
    let cpuTemperature: Double?
    let networkRxBytes: Int64?
    let networkTxBytes: Int64?
    /// When the slow readings were actually observed; nil on rows that predate this field.
    var diskObservedAt: Date?
    var temperatureObservedAt: Date?
    
    init(
        id: UUID = UUID(),
        serverId: UUID,
        timestamp: Date = Date(),
        cpuUsage: Double?,
        memoryUsage: Double?,
        diskUsage: Double?,
        cpuTemperature: Double? = nil,
        networkRxBytes: Int64? = 0,
        networkTxBytes: Int64? = 0,
        diskObservedAt: Date? = nil,
        temperatureObservedAt: Date? = nil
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
        self.diskObservedAt = diskObservedAt
        self.temperatureObservedAt = temperatureObservedAt
    }
}

extension MetricRecord {
    var observation: HistoryObservation {
        HistoryObservation(timestamp: timestamp, cpu: cpuUsage, memory: memoryUsage, disk: diskUsage,
                           temperature: cpuTemperature, networkRx: networkRxBytes, networkTx: networkTxBytes)
    }
}

// MARK: - Retention (D66)

/// One retention rule for metric history, used by the in-memory bucket and by both stores on disk
/// (SwiftData and the UserDefaults fallback): everything from the newest 24 hours, then at most one
/// sample per 5 minute window out to 7 days, nothing older. That caps a server near 2880 + 1728 records.
enum MetricsRetention {
    static let fullResolutionWindow: TimeInterval = 24 * 60 * 60
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    static let thinningInterval: TimeInterval = 5 * 60

    static func cutoff(now: Date) -> Date {
        now.addingTimeInterval(-maxAge)
    }

    /// Returns the retained records oldest first. The sample kept for a thinned window is its earliest,
    /// so a record's fate does not change as newer ones arrive and applying this twice changes nothing.
    static func apply(_ records: [MetricRecord], now: Date = Date()) -> [MetricRecord] {
        let oldest = cutoff(now: now)
        let fullResolutionStart = now.addingTimeInterval(-fullResolutionWindow)
        var kept: [MetricRecord] = []
        kept.reserveCapacity(records.count)
        var lastWindow: Int64?
        // Stored history is normally ordered already, so only an out-of-order batch pays for a sort.
        let ordered = HistoryOrdering.isOrdered(records, by: \.timestamp)
            ? records : records.sorted(by: { $0.timestamp < $1.timestamp })
        for record in ordered {
            if record.timestamp < oldest { continue }
            if record.timestamp >= fullResolutionStart {
                kept.append(record)
                continue
            }
            let window = Int64((record.timestamp.timeIntervalSince1970 / thinningInterval).rounded(.down))
            if window == lastWindow { continue }
            lastWindow = window
            kept.append(record)
        }
        return kept
    }
}

// MARK: - Aggregation (D68)

/// Averages for History and the summary tiles. Thinning keeps one sample per 5 minutes after 24 hours, so a
/// plain mean would over-weight the newest day; each sample counts for the time it represents instead.
enum MetricsAggregation {
    /// Each sample covers half the gap to each neighbour, each half capped so a polling gap does not stretch
    /// one sample over hours.
    static let maxHalfGap: TimeInterval = 10 * 60

    /// Time-weighted mean of the finite values; nil when there are none.
    static func timeWeightedMean(_ points: [(date: Date, value: Double)]) -> Double? {
        // Ties on the timestamp are ordered by value so the mean does not depend on the input order.
        let finite = points.filter { $0.value.isFinite }.sorted {
            $0.date == $1.date ? $0.value < $1.value : $0.date < $1.date
        }
        guard !finite.isEmpty else { return nil }
        var weightedSum = 0.0
        var totalWeight = 0.0
        for (index, point) in finite.enumerated() {
            var weight = 0.0
            if index > 0 {
                weight += min(point.date.timeIntervalSince(finite[index - 1].date) / 2, maxHalfGap)
            }
            if index + 1 < finite.count {
                weight += min(finite[index + 1].date.timeIntervalSince(point.date) / 2, maxHalfGap)
            }
            weightedSum += point.value * weight
            totalWeight += weight
        }
        if totalWeight > 0 { return weightedSum / totalWeight }
        return finite.map(\.value).reduce(0, +) / Double(finite.count)
    }

    static func aggregate(_ data: [MetricRecord], period: String) -> MetricsStore.AggregatedMetrics? {
        guard !data.isEmpty else { return nil }
        func series(_ value: (MetricRecord) -> Double?) -> [(date: Date, value: Double)] {
            data.compactMap { record in
                value(record).flatMap { $0.isFinite ? (date: record.timestamp, value: $0) : nil }
            }
        }
        let cpu = series { $0.cpuUsage }
        let memory = series { $0.memoryUsage }
        let disk = series { $0.diskUsage }
        let temperature = series { $0.cpuTemperature }
        return MetricsStore.AggregatedMetrics(
            period: period,
            avgCpu: timeWeightedMean(cpu) ?? 0,
            maxCpu: cpu.map(\.value).max() ?? 0,
            avgMemory: timeWeightedMean(memory) ?? 0,
            maxMemory: memory.map(\.value).max() ?? 0,
            avgDisk: timeWeightedMean(disk) ?? 0,
            avgTemperature: timeWeightedMean(temperature),
            hasCpu: !cpu.isEmpty,
            hasMemory: !memory.isEmpty
        )
    }
}

// MARK: - Store persistence helpers (items 15, 16, 34)

/// Shared failure handling for SwiftData stores. Every write runs on a short-lived context made on the same
/// container and is saved once; a failure just discards that context, so nothing another part of the app has
/// staged in the shared context is touched (no rollback of the shared context anywhere). Failures are
/// logged locally (never sent anywhere) and reported to the caller.
@MainActor
enum StorePersistence {
    /// Runs `changes` on a short-lived context, then one save; any failure is rethrown and the context dropped.
    static func commitThrowing(
        _ shared: ModelContext,
        changes: (ModelContext) throws -> Void = { _ in },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let scratch = ModelContext(shared.container)
        scratch.autosaveEnabled = false
        try changes(scratch)
        try save(scratch)
    }

    /// Same, for callers with no way to surface the error themselves: logs it and returns false.
    @discardableResult
    static func commit(
        _ shared: ModelContext,
        _ operation: String,
        logger: Logger = .store,
        changes: (ModelContext) throws -> Void = { _ in },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) -> Bool {
        do {
            try commitThrowing(shared, changes: changes, save: save)
            return true
        } catch {
            logger.error("\(operation, privacy: .public) failed: \(error, privacy: .public)")
            return false
        }
    }

    /// Deletes a row and saves; only after the save succeeds runs `afterSave` (the Keychain removal).
    /// A failed save leaves the row and the secret alone and throws.
    static func deleteRow<Model: PersistentModel>(
        _ model: Model,
        in context: ModelContext,
        logger: Logger = .store,
        save: (ModelContext) throws -> Void = { try $0.save() },
        afterSave: () -> Void
    ) throws {
        let id = model.persistentModelID
        do {
            try commitThrowing(context, changes: { scratch in
                if let row = scratch.model(for: id) as? Model { scratch.delete(row) }
            }, save: save)
        } catch {
            logger.error("Delete failed, row kept: \(error, privacy: .public)")
            throw error
        }
        afterSave()
    }

    /// Runs a throwing operation; nil on success, otherwise a message to show the user (also logged locally).
    static func attempt(
        _ operation: String,
        logger: Logger = .store,
        _ body: () throws -> Void
    ) -> String? {
        do {
            try body()
            return nil
        } catch {
            logger.error("Could not \(operation, privacy: .public): \(error, privacy: .public)")
            return "Could not \(operation): \(error.localizedDescription)"
        }
    }
}

// MARK: - Metrics Store

@Observable @MainActor
final class MetricsStore {
    static let shared = MetricsStore()
    
    private var recordsByServer: [UUID: [MetricRecord]] = [:]
    private var loadedServers: Set<UUID> = []
    /// Newest measured value per field per server. Small and separate from `recordsByServer`, so a fleet
    /// summary never needs retained history. Filled live by `addRecord` and cold by `loadLatestReadings`.
    private(set) var latestReadings: [UUID: FleetLatestReadings] = [:]
    private var latestLoaded: Set<UUID> = []
    
    private let storageKey = "com.nodex.metrics.history"
    private var saveTask: Task<Void, Never>?
    private var modelContext: ModelContext?
    private var pendingRecords: [UUID: MetricRecord] = [:]
    private var lastThinned: [UUID: Date] = [:]
    /// Bumped whenever a server's visible history changes (reading, clear, retention), so History can reuse a
    /// prepared dataset until this moves.
    private(set) var historyRevisions: [UUID: Int] = [:]
    private var lastRetention: [UUID: Date] = [:]

    func historyRevision(for serverId: UUID) -> Int { historyRevisions[serverId] ?? 0 }

    private func bumpRevision(_ serverId: UUID) { historyRevisions[serverId, default: 0] += 1 }

    private init() {}
    
    // MARK: - Add Records
    
    func addRecord(_ record: MetricRecord) {
        ensureLoaded(record.serverId)
        var bucket = recordsByServer[record.serverId] ?? []
        let inOrder = HistoryOrdering.insert(record, into: &bucket, by: \.timestamp)
        // Retention runs at its boundaries, not on every append: the first sample for a server, an
        // out-of-order or already thinnable one, or once a thinning interval has passed.
        let now = Date()
        let dueForRetention = lastRetention[record.serverId].map {
            now.timeIntervalSince($0) >= MetricsRetention.thinningInterval
        } ?? true
        let thinnable = record.timestamp < now.addingTimeInterval(-MetricsRetention.fullResolutionWindow)
        if !inOrder || thinnable || dueForRetention {
            bucket = MetricsRetention.apply(bucket, now: now)
            lastRetention[record.serverId] = now
        }
        recordsByServer[record.serverId] = bucket
        bumpRevision(record.serverId)
        loadedServers.insert(record.serverId)
        var latest = latestReadings[record.serverId] ?? FleetLatestReadings()
        latest.record(
            timestamp: record.timestamp, cpu: record.cpuUsage, memory: record.memoryUsage,
            disk: record.diskUsage, diskObservedAt: record.diskObservedAt)
        if latest != latestReadings[record.serverId] { latestReadings[record.serverId] = latest }
        pendingRecords[record.id] = record
        
        scheduleSave()
    }
    
    func addRecord(
        serverId: UUID,
        cpu: Double?,
        memory: Double?,
        disk: Double?,
        temperature: Double? = nil,
        networkRx: Int64? = 0,
        networkTx: Int64? = 0,
        diskObservedAt: Date? = nil,
        temperatureObservedAt: Date? = nil,
        timestamp: Date = Date()
    ) {
        let record = MetricRecord(
            serverId: serverId,
            timestamp: timestamp,
            cpuUsage: cpu,
            memoryUsage: memory,
            diskUsage: disk,
            cpuTemperature: temperature,
            networkRxBytes: networkRx,
            networkTxBytes: networkTx,
            diskObservedAt: diskObservedAt,
            temperatureObservedAt: temperatureObservedAt
        )
        addRecord(record)
    }
    
    // MARK: - Query Records
    
    var pendingRecordCount: Int { pendingRecords.count }

    func records(for serverId: UUID, since date: Date, now: Date = Date()) -> [MetricRecord] {
        ensureLoaded(serverId)
        guard var bucket = recordsByServer[serverId] else { return [] }
        // Samples age past 24 h while cached: thin them as a cold load would, once per interval.
        let due = lastRetention[serverId].map { abs(now.timeIntervalSince($0)) >= MetricsRetention.thinningInterval } ?? true
        if due {
            let kept = MetricsRetention.apply(bucket, now: now)
            lastRetention[serverId] = now
            if kept.count != bucket.count {
                recordsByServer[serverId] = kept
                bucket = kept
                bumpRevision(serverId)
            }
        }
        // Ordered storage: binary search for the first record in range instead of filtering everything.
        var low = 0, high = bucket.count
        while low < high {
            let mid = (low + high) / 2
            if bucket[mid].timestamp < date { low = mid + 1 } else { high = mid }
        }
        return Array(bucket[low...])
    }

    func latestRecord(for serverId: UUID) -> MetricRecord? {
        ensureLoaded(serverId)
        return recordsByServer[serverId]?.last
    }

    /// The newest value of one field per server, skipping samples where it was not measured, so slow
    /// readings (disk) survive the core-only samples recorded after them. Servers with none are omitted.
    func latestValues(for serverIDs: [UUID], _ value: (MetricRecord) -> Double?) -> [(serverId: UUID, value: Double)] {
        serverIDs.compactMap { id in
            ensureLoaded(id)
            return recordsByServer[id]?.reversed().lazy.compactMap(value).first.map { (serverId: id, value: $0) }
        }
    }

    /// Loads the latest-reading index for servers not yet in it, using four one-row queries per server
    /// instead of the retained history. A failed read leaves the server unloaded so the next call retries.
    func loadLatestReadings(for serverIDs: [UUID]) {
        for id in serverIDs where !latestLoaded.contains(id) {
            guard let loaded = fetchLatestReadings(for: id) else { continue }
            var merged = latestReadings[id] ?? FleetLatestReadings()
            merged.merge(loaded)
            if merged != latestReadings[id] { latestReadings[id] = merged }
            latestLoaded.insert(id)
        }
    }

    private func fetchLatestReadings(for serverId: UUID) -> FleetLatestReadings? {
        guard let context = modelContext else {
            // No persistent store: the fallback decodes everything once, so use the normal loader.
            ensureLoaded(serverId)
            var result = FleetLatestReadings()
            for record in recordsByServer[serverId] ?? [] {
                result.record(
                    timestamp: record.timestamp, cpu: record.cpuUsage, memory: record.memoryUsage,
                    disk: record.diskUsage, diskObservedAt: record.diskObservedAt)
            }
            return result
        }
        let cutoff = MetricsRetention.cutoff(now: Date())
        func newest(_ predicate: Predicate<MetricRecordData>) throws -> MetricRecordData? {
            var descriptor = FetchDescriptor<MetricRecordData>(
                predicate: predicate, sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            descriptor.fetchLimit = 1
            return try context.fetch(descriptor).first
        }
        do {
            var result = FleetLatestReadings()
            // A nil flag is a row written before availability existed, which counts as measured. Spelled as
            // "== nil || == true" because SQL treats "NULL != false" as not true.
            let any = try newest(#Predicate<MetricRecordData> { row in
                row.serverId == serverId && row.timestamp >= cutoff
            })
            let cpu = try newest(#Predicate<MetricRecordData> { row in
                row.serverId == serverId && row.timestamp >= cutoff
                    && (row.cpuMeasured == nil || row.cpuMeasured == true)
            })
            let memory = try newest(#Predicate<MetricRecordData> { row in
                row.serverId == serverId && row.timestamp >= cutoff
                    && (row.memoryMeasured == nil || row.memoryMeasured == true)
            })
            let disk = try newest(#Predicate<MetricRecordData> { row in
                row.serverId == serverId && row.timestamp >= cutoff
                    && (row.diskMeasured == nil || row.diskMeasured == true)
            })
            for row in [any, cpu, memory, disk].compactMap({ $0 }) {
                let record = row.toMetricRecord()
                result.record(
                    timestamp: record.timestamp,
                    cpu: row === cpu ? record.cpuUsage : nil,
                    memory: row === memory ? record.memoryUsage : nil,
                    disk: row === disk ? record.diskUsage : nil,
                    diskObservedAt: record.diskObservedAt)
            }
            return result
        } catch {
            Logger.metrics.error("Latest reading fetch failed: \(error, privacy: .public)")
            return nil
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
        /// False when no sample in the period measured it; the averages above are then placeholders, not zeroes to show.
        var hasCpu = true
        var hasMemory = true
    }
    
    func aggregatedMetrics(for serverId: UUID, last hours: Int) -> AggregatedMetrics? {
        MetricsAggregation.aggregate(records(for: serverId, lastHours: hours), period: "\(hours)h")
    }
    
    // MARK: - Export
    
    func exportCSV(for serverId: UUID, since date: Date) -> String {
        HistoryCSVFormatter.render(historyObservations(for: serverId, since: date))
    }

    /// Every qualifying observation as plain values, so a caller can format or reduce them off the main actor.
    func historyObservations(for serverId: UUID, since date: Date) -> [HistoryObservation] {
        records(for: serverId, since: date).map(\.observation)
    }
    
    // MARK: - Cleanup
    
    func clearRecords(for serverId: UUID) {
        saveTask?.cancel()
        saveTask = nil
        recordsByServer.removeValue(forKey: serverId)
        loadedServers.remove(serverId)
        lastRetention.removeValue(forKey: serverId)
        bumpRevision(serverId)
        latestReadings.removeValue(forKey: serverId)
        latestLoaded.remove(serverId)
        pendingRecords = pendingRecords.filter { $0.value.serverId != serverId }
        if let context = modelContext {
            let serverIdValue = serverId
            StorePersistence.commit(context, "Clear metric history", logger: .metrics, changes: { scratch in
                try scratch.delete(
                    model: MetricRecordData.self,
                    where: #Predicate { $0.serverId == serverIdValue }
                )
            })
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
        for id in recordsByServer.keys { bumpRevision(id) }
        lastRetention.removeAll()
        recordsByServer.removeAll()
        loadedServers.removeAll()
        latestReadings.removeAll()
        latestLoaded.removeAll()
        pendingRecords.removeAll()
        if let context = modelContext {
            // C1: bulk delete via SQL — avoids materializing every row.
            // Previously: fetch-all + loop-delete (O(N) memory for O(N) rows).
            // Now: O(1) memory, single SQL DELETE under SwiftData.
            StorePersistence.commit(context, "Clear all metric history", logger: .metrics, changes: { scratch in
                try scratch.delete(model: MetricRecordData.self)
            })
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }

    func resetAll() {
        saveTask?.cancel()
        saveTask = nil
        for id in recordsByServer.keys { bumpRevision(id) }
        lastRetention.removeAll()
        recordsByServer.removeAll()
        loadedServers.removeAll()
        latestReadings.removeAll()
        latestLoaded.removeAll()
        pendingRecords.removeAll()

        if let context = modelContext {
            // C1: same bulk-delete optimization as `clearAllRecords`.
            StorePersistence.commit(context, "Reset metric history", logger: .metrics, changes: { scratch in
                try scratch.delete(model: MetricRecordData.self)
            })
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
            self?.flush()
        }
    }
    
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        lastThinned.removeAll()
        lastRetention.removeAll()
        for id in recordsByServer.keys { bumpRevision(id) }
        loadedServers.removeAll()
        recordsByServer.removeAll()
        latestReadings.removeAll()
        latestLoaded.removeAll()
    }
    
    /// Writes the queued samples now; the 5 second timer calls this, and tests call it directly.
    func flush(save: (ModelContext) throws -> Void = { try $0.save() }) {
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
        let recordsToPersist = Array(pendingRecords.values)
        let now = Date()
        // Age prune: bulk delete by predicate on the timestamp index, O(1) Swift-side memory.
        let cutoff = MetricsRetention.cutoff(now: now)
        // Thinning (D66): rows from 24 h to 7 d keep one per 5 minutes on disk too, so a cold fetch reads
        // about 4600 rows per server. Per server at most once per thinning interval (always on the first save).
        let toThin = Set(recordsToPersist.map(\.serverId)).filter { id in
            lastThinned[id].map { now.timeIntervalSince($0) >= MetricsRetention.thinningInterval } ?? true
        }
        // One short-lived context, one save: a failed insert, prune, thinning or save is discarded whole and
        // the samples stay queued.
        let saved = StorePersistence.commit(context, "Save metric history", logger: .metrics, changes: { scratch in
            for record in recordsToPersist {
                scratch.insert(MetricRecordData(from: record))
            }
            try scratch.delete(
                model: MetricRecordData.self,
                where: #Predicate { $0.timestamp < cutoff }
            )
            for serverId in toThin {
                try Self.thinPersistedRows(for: serverId, in: scratch, now: now)
            }
        }, save: save)
        if saved {
            pendingRecords.removeAll()
            for serverId in toThin { lastThinned[serverId] = now }
        } else {
            boundPendingRecords(now: now)
        }
    }

    /// Deletes the rows between 24 h and 7 d old that MetricsRetention would thin away.
    private static func thinPersistedRows(for serverId: UUID, in context: ModelContext, now: Date) throws {
        let oldest = MetricsRetention.cutoff(now: now)
        let dayStart = now.addingTimeInterval(-MetricsRetention.fullResolutionWindow)
        let descriptor = FetchDescriptor<MetricRecordData>(
            predicate: #Predicate { $0.serverId == serverId && $0.timestamp >= oldest && $0.timestamp < dayStart },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        let rows = try context.fetch(descriptor)
        let kept = Set(MetricsRetention.apply(rows.map { $0.toMetricRecord() }, now: now).map(\.id))
        for row in rows where !kept.contains(row.id) {
            context.delete(row)
        }
    }

    /// While the disk keeps failing the queue is held to what retention keeps, so it cannot grow without bound.
    private func boundPendingRecords(now: Date) {
        var kept: [UUID: MetricRecord] = [:]
        for group in Dictionary(grouping: pendingRecords.values, by: \.serverId).values {
            for record in MetricsRetention.apply(group, now: now) {
                kept[record.id] = record
            }
        }
        pendingRecords = kept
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
                recordsByServer[serverId] = MetricsRetention.apply(decoded.filter { $0.serverId == serverId })
            }
            return
        }
        
        let serverIdValue = serverId
        let now = Date()
        let cutoff = MetricsRetention.cutoff(now: now)
        let descriptor = FetchDescriptor<MetricRecordData>(
            predicate: #Predicate { $0.serverId == serverIdValue && $0.timestamp >= cutoff },
            sortBy: [SortDescriptor(\.timestamp)]
        )

        do {
            let data = try context.fetch(descriptor)
            recordsByServer[serverId] = MetricsRetention.apply(data.map { $0.toMetricRecord() }, now: now)
        } catch {
            Logger.metrics.error("Metric history fetch failed: \(error, privacy: .public)")
            // Not loaded: the next read retries instead of treating an empty cache as empty history.
            loadedServers.remove(serverId)
        }
    }
}
