//
//  SyncManager.swift
//  Teslatlas
//
//  Actor-based sync manager for TeslaMate data
//
//  IMPORTANT: This is READ-ONLY. Never writes data back to TeslaMate.
//  Incremental sync optimization: Only fetches data since last sync to minimize API calls.

import Foundation
import Dispatch
import SwiftData
import CoreLocation
import MapKit
import OSLog
import Darwin
import Accelerate
import Metal
import MetalPerformanceShadersGraph

actor SyncManager {
    private let dataSource: TeslaMateDataSource
    private let persistence: PersistenceController
    private let logger = Logger(subsystem: "com.teslatlas.sync", category: "SyncManager")
    private let traceCache = TraceCache()
    private let localRouteCache = LocalRouteCache()
    private let localRouteRenderCache = LocalRouteRenderCache()
    private let routePrefetchCooldown: TimeInterval = 60 * 60
    private let traceRefreshTTL: TimeInterval = 12 * 60 * 60
    private let hotspotAnalysisKey = "hotspotAnalysis"
    private let hotspotAnalysisTTL: TimeInterval = 12 * 60 * 60

    private struct ActiveTask {
        let id: UUID
        let task: Task<Void, Error>
    }

    private var activeRecentSync: ActiveTask?
    private var activeSnapshotRefresh: ActiveTask?
    private var pendingSnapshotRefresh: (from: Date, to: Date)?
    private var activeEnsureHistory: ActiveTask?
    private var pendingEnsureHistoryDaysBack: Int?
    private var isPrefetchingTrace = false
    private var isPrefetchingLocalRoutes = false
    private var isPrefetchingHotspots = false
    private var activeTraceRefreshTasks: [TraceCacheKey: Task<Void, Never>] = [:]

    enum SyncStatus: Equatable {
        case idle
        case syncing(progress: Double)
        case error(String)
        
        static func == (lhs: SyncStatus, rhs: SyncStatus) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle): return true
            case (.syncing(let p1), .syncing(let p2)): return p1 == p2
            case (.error(let e1), .error(let e2)): return e1 == e2
            default: return false
            }
        }
    }
    
    private(set) var status: SyncStatus = .idle
    private var statusContinuations: [UUID: AsyncStream<SyncStatus>.Continuation] = [:]
    private let lastSyncKey = "lastSyncDate"
    
    init(dataSource: TeslaMateDataSource, persistence: PersistenceController) {
        self.dataSource = dataSource
        self.persistence = persistence
    }

    deinit {
        for continuation in statusContinuations.values {
            continuation.finish()
        }
        statusContinuations.removeAll()
    }

    func statusUpdates() -> AsyncStream<SyncStatus> {
        AsyncStream { continuation in
            let id = UUID()
            statusContinuations[id] = continuation
            continuation.yield(status)

            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeStatusContinuation(id: id)
                }
            }
        }
    }

    private func removeStatusContinuation(id: UUID) {
        statusContinuations[id]?.finish()
        statusContinuations[id] = nil
    }

    private func setStatus(_ newStatus: SyncStatus) {
        status = newStatus
        for continuation in statusContinuations.values {
            continuation.yield(newStatus)
        }
    }
    
    // MARK: - Initial Sync

    func initialSync(historyMonths: Int = 12, startDate: Date? = nil) async throws {
        setStatus(.syncing(progress: 0.0))
        
        status = .syncing(progress: 0.0)

        do {
            await refreshGlobalSettings()
            // Fetch cars
            let cars = try await dataSource.fetchCars()
            guard let car = selectCar(from: cars) else {
                throw TeslaMateError.noCarsFound
            }
            if preferredCarId() == nil {
                UserDefaults.standard.set(car.id, forKey: "selectedCarId")
            }
            
            // Store or Update car info
            let context = persistence.newBackgroundContext()
            let userConfiguredCapacity = await userConfiguredCapacity()
            try upsertCars(cars, context: context, preferredCarId: preferredCarId(), userConfiguredCapacity: userConfiguredCapacity)
            try context.save()
            
            // Determine history window
            let now = Date()
            let historyStart: Date
            if let startDate {
                historyStart = startDate
            } else if historyMonths <= 0 {
                historyStart = Date.distantPast
            } else {
                historyStart = Calendar.current.date(byAdding: .month, value: -historyMonths, to: now) ?? now
            }
            
            // Parallel fetch of drives and charges
            async let drivesTask = dataSource.fetchDrives(for: car.id, from: historyStart, to: now, minDistanceKm: nil)
            async let chargesTask = dataSource.fetchCharges(for: car.id, from: historyStart, to: now)
            
            let (drives, charges) = try await (drivesTask, chargesTask)
            let chargeCapacity = userConfiguredCapacity ?? 0
            let normalizedCharges = normalizedCharges(charges, nominalCapacity: chargeCapacity)
            
            try await persistChunk(context: context, drives: drives, charges: normalizedCharges, carId: car.id)
            
            // Battery Health
            let batteryCapacity = userConfiguredCapacity ?? 75.0 // Fallback
            let batteryHistory = try await dataSource.fetchBatteryHealthHistory(for: car.id, nominalCapacity: batteryCapacity)
            try await persistBatteryHistory(context: context, history: batteryHistory)

            // Refresh live status
            if let status = try? await dataSource.fetchStatus(for: car.id) {
                let carDescriptor = FetchDescriptor<CarEntity>(predicate: #Predicate { $0.id == car.id })
                if let existingCar = try context.fetch(carDescriptor).first {
                    existingCar.batteryLevel = status.batteryLevel
                    existingCar.estimatedRangeKm = status.estimatedRangeKm
                    existingCar.odometerKm = status.odometer
                    existingCar.isCharging = status.isCharging
                    existingCar.firmwareVersion = status.firmwareVersion
                }
            }
            
            try context.save()
            
            setStatus(.idle)
            UserDefaults.standard.set(now, forKey: lastSyncKey)
        } catch {
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }
    
    private func preferredCarId() -> Int? {
        let value = UserDefaults.standard.integer(forKey: "selectedCarId")
        return value > 0 ? value : nil
    }

    private func selectCar(from cars: [Car]) -> Car? {
        if let preferred = preferredCarId(),
           let match = cars.first(where: { $0.id == preferred }) {
            return match
        }
        return cars.first
    }

    private func selectCarEntity(from cars: [CarEntity]) -> CarEntity? {
        if let preferred = preferredCarId(),
           let match = cars.first(where: { $0.id == preferred }) {
            return match
        }
        return cars.first
    }

    private func upsertCars(
        _ cars: [Car],
        context: ModelContext,
        preferredCarId: Int?,
        userConfiguredCapacity: Double?
    ) throws {
        for car in cars {
            let descriptor = FetchDescriptor<CarEntity>(predicate: #Predicate { $0.id == car.id })
            let existing = try context.fetch(descriptor).first
            let normalizedEfficiency: Double? = {
                guard let eff = car.efficiencyWhPerKm else { return nil }
                return eff < 1.0 ? eff * 1000.0 : eff
            }()
            if let existing {
                existing.name = car.name
                existing.model = car.model
                existing.vin = car.vin
                existing.firmwareVersion = car.firmwareVersion
                existing.efficiencyWhPerKm = normalizedEfficiency
                if preferredCarId == car.id, let userConfiguredCapacity {
                    existing.originalBatteryCapacity = userConfiguredCapacity
                }
            } else {
                let entity = CarEntity(
                    id: car.id,
                    name: car.name,
                    model: car.model,
                    vin: car.vin,
                    firmwareVersion: car.firmwareVersion,
                    efficiencyWhPerKm: normalizedEfficiency,
                    originalBatteryCapacity: preferredCarId == car.id ? userConfiguredCapacity : nil
                )
                context.insert(entity)
            }
        }
    }

    private func userConfiguredCapacity() async -> Double? {
        let context = persistence.newBackgroundContext()
        let descriptor = FetchDescriptor<VehicleProfile>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        guard let profile = try? context.fetch(descriptor).first else { return nil }
        return profile.estimatedUsableKWh
    }

    private func normalizedCharges(_ charges: [ChargeSession], nominalCapacity: Double) -> [ChargeSession] {
        guard nominalCapacity > 0 else { return charges }
        return charges.map { charge in
            guard !charge.isDC,
                  let startSoc = charge.startSoc,
                  let endSoc = charge.endSoc else {
                return charge
            }
            let delta = max(0, endSoc - startSoc)
            guard delta > 0 else { return charge }
            let expected = (Double(delta) / 100.0) * nominalCapacity
            let current = charge.energyAddedKWh
            let shouldReplace = current <= 0 || current > expected * 1.8
            guard shouldReplace else { return charge }
            return ChargeSession(
                id: charge.id,
                carId: charge.carId,
                startDate: charge.startDate,
                endDate: charge.endDate,
                locationName: charge.locationName,
                address: charge.address,
                geofence: charge.geofence,
                isDC: charge.isDC,
                durationSeconds: charge.durationSeconds,
                energyAddedKWh: expected,
                energyUsedKWh: charge.energyUsedKWh,
                tempC: charge.tempC,
                startSoc: charge.startSoc,
                endSoc: charge.endSoc,
                startRatedRangeKm: charge.startRatedRangeKm,
                endRatedRangeKm: charge.endRatedRangeKm,
                chargeRateKmPerHour: charge.chargeRateKmPerHour,
                maxChargerPowerKW: charge.maxChargerPowerKW
            )
        }
    }

    // MARK: - Incremental Sync
    
    func syncRecentData() async throws {
        if let activeRecentSync {
            return try await activeRecentSync.task.value
        }

        let id = UUID()
        let task = Task { try await self.performRecentSync() }
        activeRecentSync = ActiveTask(id: id, task: task)
        Task { [weak self] in
            _ = await task.result
            await self?.clearActiveRecentSync(id: id)
        }
        return try await task.value
    }

    private func clearActiveRecentSync(id: UUID) {
        if activeRecentSync?.id == id {
            activeRecentSync = nil
        }
    }

    private func performRecentSync() async throws {
        let syncStart = Date()
        setStatus(.syncing(progress: 0.0))
        
        status = .syncing(progress: 0.0)

        do {
            await refreshGlobalSettings()
            let context = persistence.newBackgroundContext()
            setStatus(.syncing(progress: 0.05))
            
            // Get sync state
            let descriptor = FetchDescriptor<SyncStateEntity>()
            let syncStates = try context.fetch(descriptor)
            let syncState = syncStates.first ?? SyncStateEntity()
            
            // Get car
            let carDescriptor = FetchDescriptor<CarEntity>()
            var cars = try context.fetch(carDescriptor)
            var car = selectCarEntity(from: cars)

            if car == nil, let dbClient = dataSource as? TeslaMateDBClient {
                if let dbCars = try? await dbClient.fetchCars() {
                    let userConfiguredCapacity = await userConfiguredCapacity()
                    try upsertCars(dbCars, context: context, preferredCarId: preferredCarId(), userConfiguredCapacity: userConfiguredCapacity)
                    try context.save()
                    cars = try context.fetch(carDescriptor)
                    car = selectCarEntity(from: cars)
                }
            }

            guard let car else {
                throw TeslaMateError.noCarsFound
            }
            let nominalCapacity = car.originalBatteryCapacity ?? 0.0
            
            let now = Date()
            let lastDriveSync = syncState.lastDriveSyncDate ?? Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
            let lastChargeSync = syncState.lastChargeSyncDate ?? Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
            
            // Fetch new data
            async let drivesTask = dataSource.fetchDrives(for: car.id, from: lastDriveSync, to: now, minDistanceKm: nil)
            async let chargesTask = dataSource.fetchCharges(for: car.id, from: lastChargeSync, to: now)
            async let batteryTask = dataSource.fetchBatteryHealthHistory(for: car.id, nominalCapacity: nominalCapacity)
            setStatus(.syncing(progress: 0.15))
            
            let (drives, charges, batteryHistory) = try await (drivesTask, chargesTask, batteryTask)
            let normalizedCharges = normalizedCharges(charges, nominalCapacity: nominalCapacity)
            setStatus(.syncing(progress: 0.45))
            
            try await persistChunk(context: context, drives: drives, charges: normalizedCharges, carId: car.id)
            try await persistBatteryHistory(context: context, history: batteryHistory)
            setStatus(.syncing(progress: 0.75))
            
            // Refresh live status
            if let status = try? await dataSource.fetchStatus(for: car.id) {
                car.batteryLevel = status.batteryLevel
                car.estimatedRangeKm = status.estimatedRangeKm
                car.odometerKm = status.odometer
                car.isCharging = status.isCharging
                car.firmwareVersion = status.firmwareVersion
            }
            setStatus(.syncing(progress: 0.85))
            
            setStatus(.syncing(progress: 0.95))
            
            // Update sync state
            syncState.lastDriveSyncDate = now
            syncState.lastChargeSyncDate = now
            if let latestSnapshot = batteryHistory.first?.timestamp {
                syncState.lastBatterySnapshotDate = latestSnapshot
            }
            
            try context.save()
            let duration = Date().timeIntervalSince(syncStart)
            SyncDiagnosticsStore.recordRecentSync(
                date: now,
                duration: duration,
                driveCount: drives.count,
                chargeCount: normalizedCharges.count
            )

            Task { [weak self] in
                await self?.prefetchRecentPolylinesIfNeeded(carId: car.id)
            }
            setStatus(.syncing(progress: 1.0))
            
            setStatus(.idle)
        } catch {
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }
    
    // MARK: - Load More History
    
    func loadMoreHistory(monthsBack: Int) async throws {
        setStatus(.syncing(progress: 0.0))
        
        do {
            let context = persistence.newBackgroundContext()
            let now = Date()
            
            // Get car
            let cars = try context.fetch(FetchDescriptor<CarEntity>())
            guard let car = selectCarEntity(from: cars) else { throw TeslaMateError.noCarsFound }
            
            // Find oldest data point
            var descriptor = FetchDescriptor<DriveEntity>(sortBy: [SortDescriptor(\.startDate, order: .forward)])
            descriptor.fetchLimit = 1
            let oldestDrive = try context.fetch(descriptor).first?.startDate
            
            var chargeDescriptor = FetchDescriptor<ChargeSessionEntity>(sortBy: [SortDescriptor(\.startDate, order: .forward)])
            chargeDescriptor.fetchLimit = 1
            let oldestCharge = try context.fetch(chargeDescriptor).first?.startDate
            
            // Use oldest date found, or now if no data
            let anchorDate = [oldestDrive, oldestCharge].compactMap { $0 }.min() ?? Date()
            let fromDate = Calendar.current.date(byAdding: .month, value: -monthsBack, to: anchorDate) ?? anchorDate
            
            // Fetch older data
            async let drivesTask = dataSource.fetchDrives(for: car.id, from: fromDate, to: anchorDate, minDistanceKm: nil)
            async let chargesTask = dataSource.fetchCharges(for: car.id, from: fromDate, to: anchorDate)
            
            let (drives, charges) = try await (drivesTask, chargesTask)
            
            try await persistChunk(context: context, drives: drives, charges: charges, carId: car.id)
            
            try context.save()
            setStatus(.idle)
            UserDefaults.standard.set(now, forKey: lastSyncKey)
        } catch {
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }
    
    // MARK: - Persistence Helpers
    
    private func persistChunk(context: ModelContext, drives: [Drive], charges: [ChargeSession], carId: Int) async throws {
        let chunkStart = Date()
        let initialMemory = currentMemoryFootprintMB()

        var driveLookup = Dictionary(uniqueKeysWithValues: try await fetchExistingDriveEntities(
            ids: drives.map(\.id),
            context: context
        ).map { ($0.id, $0) })

        try await upsertDrives(drives, into: &driveLookup, context: context)

        var chargeLookup = Dictionary(uniqueKeysWithValues: try await fetchExistingChargeEntities(
            ids: charges.map(\.id),
            context: context
        ).map { ($0.id, $0) })

        try await upsertCharges(charges, into: &chargeLookup, context: context)

        let elapsed = Date().timeIntervalSince(chunkStart)
        let finalMemory = currentMemoryFootprintMB()
        if let initialMemory, let finalMemory {
            logger.info("Persisted chunk for car \(carId, privacy: .public) in \(elapsed, format: .fixed(precision: 2))s | mem start: \(initialMemory, format: .fixed(precision: 1)) MB → \(finalMemory, format: .fixed(precision: 1)) MB")
        } else {
            logger.info("Persisted chunk for car \(carId, privacy: .public) in \(elapsed, format: .fixed(precision: 2))s")
        }
    }

    private func upsertDrives(_ drives: [Drive], into lookup: inout [Int: DriveEntity], context: ModelContext) async throws {
        for driveBatch in chunked(drives) {
            for drive in driveBatch {
                let entity = lookup[drive.id] ?? DriveEntity(
                    id: drive.id,
                    carId: drive.carId,
                    startDate: drive.startDate,
                    endDate: drive.endDate,
                    distanceKm: drive.distanceKm,
                    durationSeconds: drive.durationSeconds
                )
                // Update fields
                entity.startDate = drive.startDate
                entity.endDate = drive.endDate
                entity.distanceKm = drive.distanceKm
                entity.durationSeconds = drive.durationSeconds
                entity.avgSpeedKph = drive.avgSpeedKph
                entity.maxSpeedKph = drive.maxSpeedKph
                entity.energyUsedKWh = drive.energyUsedKWh
                entity.efficiencyWhPerKm = drive.efficiencyWhPerKm
                entity.startAddress = drive.startAddress
                entity.endAddress = drive.endAddress
                entity.startGeofence = drive.startGeofence
                entity.endGeofence = drive.endGeofence
                entity.startLatitude = drive.startLatitude
                entity.startLongitude = drive.startLongitude
                entity.endLatitude = drive.endLatitude
                entity.endLongitude = drive.endLongitude
                entity.outsideTempAvgC = drive.outsideTempAvgC
                entity.startRatedRangeKm = drive.startRatedRangeKm
                entity.endRatedRangeKm = drive.endRatedRangeKm
                if let polyline = drive.encodedPolyline {
                    entity.encodedPolyline = polyline.data(using: .utf8)
                }

                if lookup[drive.id] == nil {
                    lookup[drive.id] = entity
                    context.insert(entity)
                }
            }
            try context.save()
            await Task.yield()
        }
    }

    private func upsertCharges(_ charges: [ChargeSession], into lookup: inout [Int: ChargeSessionEntity], context: ModelContext) async throws {
        for chargeBatch in chunked(charges) {
            for charge in chargeBatch {
                let entity = lookup[charge.id] ?? ChargeSessionEntity(
                    id: charge.id,
                    carId: charge.carId,
                    startDate: charge.startDate,
                    endDate: charge.endDate,
                    isDC: charge.isDC,
                    durationSeconds: charge.durationSeconds,
                    energyAddedKWh: charge.energyAddedKWh
                )
                // Update fields
                entity.startDate = charge.startDate
                entity.endDate = charge.endDate
                entity.isDC = charge.isDC
                entity.durationSeconds = charge.durationSeconds
                entity.energyAddedKWh = charge.energyAddedKWh
                entity.locationName = charge.locationName
                entity.address = charge.address
                entity.geofence = charge.geofence
                entity.energyUsedKWh = charge.energyUsedKWh
                entity.tempC = charge.tempC
                entity.startSoc = charge.startSoc
                entity.endSoc = charge.endSoc
                entity.chargeRateKmPerHour = charge.chargeRateKmPerHour
                entity.maxChargerPowerKW = charge.maxChargerPowerKW

                if lookup[charge.id] == nil {
                    lookup[charge.id] = entity
                    context.insert(entity)
                }
            }
            try context.save()
            await Task.yield()
        }
    }

    private func fetchExistingDriveEntities(ids: [Int], context: ModelContext, batchSize: Int = 500) async throws -> [DriveEntity] {
        guard !ids.isEmpty else { return [] }

        var entities: [DriveEntity] = []
        for idChunk in chunked(ids, size: batchSize) {
            let descriptor = await MainActor.run {
                FetchDescriptor<DriveEntity>(predicate: #Predicate { idChunk.contains($0.id) })
            }
            entities.append(contentsOf: try context.fetch(descriptor))
        }
        return entities
    }

    private func fetchExistingChargeEntities(ids: [Int], context: ModelContext, batchSize: Int = 500) async throws -> [ChargeSessionEntity] {
        guard !ids.isEmpty else { return [] }

        var entities: [ChargeSessionEntity] = []
        for idChunk in chunked(ids, size: batchSize) {
            let descriptor = await MainActor.run {
                FetchDescriptor<ChargeSessionEntity>(predicate: #Predicate { idChunk.contains($0.id) })
            }
            entities.append(contentsOf: try context.fetch(descriptor))
        }
        return entities
    }

    private func chunked<T>(_ array: [T], size: Int = 250) -> [[T]] {
        guard size > 0 else { return [array] }
        var result: [[T]] = []
        var startIndex = 0
        while startIndex < array.count {
            let endIndex = min(startIndex + size, array.count)
            result.append(Array(array[startIndex..<endIndex]))
            startIndex = endIndex
        }
        return result
    }

    private func currentMemoryFootprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    // MARK: - Route Caching

    func ensurePolylines(
        forDriveIds driveIds: [Int],
        maxPoints: Int = 800,
        progressHandler: ((Double) -> Void)? = nil
    ) async {
        guard let dbClient = dataSource as? TeslaMateDBClient else { return }
        if driveIds.isEmpty { return }

        let uniqueIds = Array(Set(driveIds)).sorted()
        let context = persistence.newBackgroundContext()
        let descriptor = await MainActor.run {
            FetchDescriptor<DriveEntity>(predicate: #Predicate { uniqueIds.contains($0.id) })
        }
        let drives: [DriveEntity] = (try? context.fetch(descriptor)) ?? []
        var driveById: [Int: DriveEntity] = [:]
        driveById.reserveCapacity(drives.count)
        var missingIds: [Int] = []
        missingIds.reserveCapacity(uniqueIds.count)
        for drive in drives {
            driveById[drive.id] = drive
            if drive.encodedPolyline == nil {
                missingIds.append(drive.id)
            }
        }
        guard !missingIds.isEmpty else { return }

        var pendingSaves = 0
        let totalCount = max(1, missingIds.count)

        if progressHandler != nil {
            for (index, driveId) in missingIds.enumerated() {
                do {
                    guard let entity = driveById[driveId] else { continue }
                    let coords = try await dbClient.fetchDriveRouteCoordinates(driveId: driveId, maxPoints: maxPoints)
                    guard coords.count > 1 else { continue }

                    let encoded = Drive.encodePolyline(coords)
                    guard !encoded.isEmpty else { continue }

                    entity.encodedPolyline = encoded.data(using: .utf8)
                    pendingSaves += 1
                    if pendingSaves % 5 == 0 {
                        try context.save()
                    }
                } catch {
                    continue
                }
                progressHandler?(Double(index + 1) / Double(totalCount))
                if index % 8 == 0 {
                    await Task.yield()
                }
            }
        } else {
            // Use standard parallel fetching
            do {
                var results: [(Int, Data?)] = []
                results.reserveCapacity(missingIds.count)
                let maxConcurrent = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
                await withTaskGroup(of: (Int, Data?).self) { group in
                    var iterator = missingIds.makeIterator()
                    let initial = min(maxConcurrent, missingIds.count)
                    for _ in 0..<initial {
                        guard let driveId = iterator.next() else { continue }
                        group.addTask {
                            do {
                                let coords = try await dbClient.fetchDriveRouteCoordinates(driveId: driveId, maxPoints: maxPoints)
                                guard coords.count > 1 else { return (driveId, nil) }
                                let encoded = Drive.encodePolyline(coords)
                                guard !encoded.isEmpty else { return (driveId, nil) }
                                return (driveId, encoded.data(using: .utf8))
                            } catch {
                                return (driveId, nil)
                            }
                        }
                    }

                    while let result = await group.next() {
                        results.append(result)
                        if let nextId = iterator.next() {
                            group.addTask {
                                do {
                                    let coords = try await dbClient.fetchDriveRouteCoordinates(driveId: nextId, maxPoints: maxPoints)
                                    guard coords.count > 1 else { return (nextId, nil) }
                                    let encoded = Drive.encodePolyline(coords)
                                    guard !encoded.isEmpty else { return (nextId, nil) }
                                    return (nextId, encoded.data(using: .utf8))
                                } catch {
                                    return (nextId, nil)
                                }
                            }
                        }
                    }
                }

                for (driveId, data) in results {
                    guard let data, let entity = driveById[driveId] else { continue }
                    entity.encodedPolyline = data
                    pendingSaves += 1
                    if pendingSaves % 10 == 0 {
                        try? context.save()
                    }
                }
            }
        }

        if pendingSaves > 0 {
            try? context.save()
        }
    }

    private func prefetchRecentPolylinesIfNeeded(
        carId: Int,
        daysBack: Int = 30,
        maxPoints: Int = 900
    ) async {
        let now = Date()
        if let lastPrefetch = SyncDiagnosticsStore.lastRoutePrefetchDate(),
           now.timeIntervalSince(lastPrefetch) < routePrefetchCooldown {
            return
        }

        let cutoff = Calendar.current.date(byAdding: .day, value: -daysBack, to: now) ?? now
        let context = persistence.newBackgroundContext()
        let descriptor = await MainActor.run {
            var descriptor = FetchDescriptor<DriveEntity>(
                predicate: #Predicate {
                    $0.carId == carId && $0.startDate >= cutoff && $0.encodedPolyline == nil
                }
            )
            descriptor.sortBy = [SortDescriptor(\.startDate, order: .reverse)]
            descriptor.fetchLimit = 120
            return descriptor
        }

        let drives: [DriveEntity] = (try? context.fetch(descriptor)) ?? []
        let ids = drives.map(\.id)
        guard !ids.isEmpty else { return }

        let prefetchStart = Date()
        await ensurePolylines(forDriveIds: ids, maxPoints: maxPoints)
        let duration = Date().timeIntervalSince(prefetchStart)
        SyncDiagnosticsStore.recordRoutePrefetch(date: Date(), duration: duration, driveCount: ids.count)
    }

    func fetchDriveRouteSamples(driveId: Int, maxPoints: Int = 400) async throws -> [(coordinate: CLLocationCoordinate2D, speed: Double)] {
        guard let dbClient = dataSource as? TeslaMateDBClient else { return [] }
        return try await dbClient.fetchDriveRouteSamples(driveId: driveId, maxPoints: maxPoints)
    }

    func fetchChargeSamples(for chargeProcessId: Int) async throws -> [ChargeSample] {
        return try await dataSource.fetchChargeSamples(for: chargeProcessId)
    }

    func refreshChargeLocations(from: Date, to: Date) async throws {
        let context = persistence.newBackgroundContext()
        let carDescriptor = FetchDescriptor<CarEntity>()
        var cars = try context.fetch(carDescriptor)
        var car = selectCarEntity(from: cars)

        if car == nil, let dbClient = dataSource as? TeslaMateDBClient {
            if let dbCars = try? await dbClient.fetchCars() {
                let userConfiguredCapacity = await userConfiguredCapacity()
                try upsertCars(dbCars, context: context, preferredCarId: preferredCarId(), userConfiguredCapacity: userConfiguredCapacity)
                try context.save()
                cars = try context.fetch(carDescriptor)
                car = selectCarEntity(from: cars)
            }
        }

        guard let car else { throw TeslaMateError.noCarsFound }

        let charges = try await dataSource.fetchCharges(for: car.id, from: from, to: to)
        let normalized = normalizedCharges(charges, nominalCapacity: car.originalBatteryCapacity ?? 0)
        try await persistChargesOnly(context: context, charges: normalized)
    }

    func fetchDrivePolylinesInBounds(
        from: Date,
        to: Date,
        bounds: GeoBounds,
        maxDrives: Int,
        maxPoints: Int,
        cacheKey: String?,
        forceRefresh: Bool = false
    ) async throws -> (encoded: [String], needsRefresh: Bool) {
        guard let dbClient = dataSource as? TeslaMateDBClient else {
            return (encoded: [], needsRefresh: false)
        }
        let cars = try await dataSource.fetchCars()
        guard let car = selectCar(from: cars) else { throw TeslaMateError.noCarsFound }

        let fromDay = Int(floor(from.timeIntervalSince1970 / 86_400.0))
        let toDay = Int(floor(to.timeIntervalSince1970 / 86_400.0))

        var driveIds: [Int] = []
        var needsRefresh = false
        var usedCache = false

        if !forceRefresh, let cacheKey {
            let cacheKey = LocalRouteCacheKey(
                carId: car.id,
                fromDay: fromDay,
                toDay: toDay,
                maxDrives: maxDrives,
                maxPoints: maxPoints,
                regionKey: cacheKey
            )
            if let cached = await localRouteCache.value(for: cacheKey) {
                driveIds = cached.driveIds
                needsRefresh = cached.isStale
                usedCache = true
            }
        }

        if forceRefresh || (!usedCache && driveIds.isEmpty) {
            driveIds = try await dbClient.fetchDriveIdsInBounds(
                carId: car.id,
                from: from,
                to: to,
                bounds: bounds,
                limit: maxDrives
            )
            if let cacheKey {
                let entry = LocalRouteCacheEntry(driveIds: driveIds, timestamp: Date())
                let key = LocalRouteCacheKey(
                    carId: car.id,
                    fromDay: fromDay,
                    toDay: toDay,
                    maxDrives: maxDrives,
                    maxPoints: maxPoints,
                    regionKey: cacheKey
                )
                await localRouteCache.store(entry, for: key)
            }
            needsRefresh = false
        }
        guard !driveIds.isEmpty else { return (encoded: [], needsRefresh: needsRefresh) }

        await ensurePolylines(forDriveIds: driveIds, maxPoints: maxPoints)

        let context = persistence.newBackgroundContext()
        let driveIdSnapshot = driveIds
        let descriptor = await MainActor.run {
            FetchDescriptor<DriveEntity>(predicate: #Predicate { driveIdSnapshot.contains($0.id) })
        }
        let drives: [DriveEntity] = (try? context.fetch(descriptor)) ?? []
        let encoded: [String] = drives.compactMap { drive in
            guard let data = drive.encodedPolyline,
                  let encoded = String(data: data, encoding: .utf8),
                  !encoded.isEmpty else { return nil }
            return encoded
        }
        return (encoded: encoded, needsRefresh: needsRefresh)
    }

    func fetchLocalRouteRender(
        from: Date,
        to: Date,
        bounds: GeoBounds,
        maxDrives: Int,
        maxPoints: Int,
        regionKey: String,
        minDistanceMeters: Double,
        forceRefresh: Bool = false
    ) async throws -> (polylines: [[CLLocationCoordinate2D]], needsRefresh: Bool) {
        guard dataSource is TeslaMateDBClient else { return ([], false) }
        let renderStart = Date()
        let spanDays = max(1, Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0)
        let cars = try await dataSource.fetchCars()
        guard let car = selectCar(from: cars) else { throw TeslaMateError.noCarsFound }

        let fromDay = Int(floor(from.timeIntervalSince1970 / 86_400.0))
        let toDay = Int(floor(to.timeIntervalSince1970 / 86_400.0))
        let minBucket = LocalRouteConfig.minDistanceBucket(for: minDistanceMeters)

        let renderKey = LocalRouteRenderCacheKey(
            carId: car.id,
            fromDay: fromDay,
            toDay: toDay,
            maxDrives: maxDrives,
            maxPoints: maxPoints,
            minDistanceBucket: minBucket,
            regionKey: regionKey
        )

        if !forceRefresh, let cached = await localRouteRenderCache.value(for: renderKey) {
            let duration = Date().timeIntervalSince(renderStart)
            logger.debug("Local route cache hit: spanDays=\(spanDays, privacy: .public) polylines=\(cached.polylines.count, privacy: .public) duration=\(duration, privacy: .public)s")
            return (cached.polylines, cached.isStale)
        }

        let result = try await fetchDrivePolylinesInBounds(
            from: from,
            to: to,
            bounds: bounds,
            maxDrives: maxDrives,
            maxPoints: maxPoints,
            cacheKey: regionKey,
            forceRefresh: forceRefresh
        )
        guard !result.encoded.isEmpty else { return ([], result.needsRefresh) }

        let rendered = await Task.detached(priority: .utility) {
            Self.buildLocalRouteCoordinates(from: result.encoded, minDistanceMeters: minDistanceMeters)
        }.value

        if !rendered.isEmpty {
            let entry = LocalRouteRenderCacheEntry(polylines: rendered, timestamp: Date())
            await localRouteRenderCache.store(entry, for: renderKey)
        }

        let duration = Date().timeIntervalSince(renderStart)
        logger.debug("Local route render: spanDays=\(spanDays, privacy: .public) polylines=\(rendered.count, privacy: .public) duration=\(duration, privacy: .public)s")
        return (rendered, result.needsRefresh)
    }

    nonisolated private static func buildLocalRouteCoordinates(
        from encoded: [String],
        minDistanceMeters: Double
    ) -> [[CLLocationCoordinate2D]] {
        guard !encoded.isEmpty else { return [] }
        func decodeRange(_ range: Range<Int>) -> [[CLLocationCoordinate2D]] {
            var local: [[CLLocationCoordinate2D]] = []
            local.reserveCapacity(range.count)
            for index in range {
                let points = Drive.decodePolylinePoints(encoded[index])
                guard points.count > 1 else { continue }
                var coords: [CLLocationCoordinate2D] = []
                coords.reserveCapacity(points.count)
                for point in points {
                    coords.append(CLLocationCoordinate2D(latitude: point.x, longitude: point.y))
                }
                let thinned = thinCoordinates(coords, minDistanceMeters: minDistanceMeters)
                guard thinned.count > 1 else { continue }
                local.append(thinned)
            }
            return local
        }

        let workerCount = min(max(1, ProcessInfo.processInfo.activeProcessorCount), encoded.count)
        guard workerCount > 1, encoded.count >= 12 else {
            return decodeRange(0..<encoded.count)
        }

        let chunkSize = (encoded.count + workerCount - 1) / workerCount
        let lock = NSLock()
        var paths: [[CLLocationCoordinate2D]] = []
        paths.reserveCapacity(encoded.count)

        DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
            let start = worker * chunkSize
            let end = min(start + chunkSize, encoded.count)
            guard start < end else { return }
            let local = decodeRange(start..<end)
            guard !local.isEmpty else { return }
            lock.lock()
            paths.append(contentsOf: local)
            lock.unlock()
        }

        return paths
    }

    nonisolated private static func thinCoordinates(
        _ coordinates: [CLLocationCoordinate2D],
        minDistanceMeters: Double
    ) -> [CLLocationCoordinate2D] {
        guard coordinates.count > 2, minDistanceMeters > 0 else { return coordinates }
        var output: [CLLocationCoordinate2D] = []
        output.reserveCapacity(coordinates.count)
        var lastPoint = MKMapPoint(coordinates[0])
        output.append(coordinates[0])

        for point in coordinates.dropFirst().dropLast() {
            let mapPoint = MKMapPoint(point)
            if mapPoint.distance(to: lastPoint) >= minDistanceMeters {
                output.append(point)
                lastPoint = mapPoint
            }
        }

        if let last = coordinates.last {
            output.append(last)
        }
        return output
    }

    private func traceSampleTarget(maxSegments: Int, spanDays: Int) -> Int {
        let multiplier: Double
        switch spanDays {
        case 0..<90:
            multiplier = 12
        case 90..<180:
            multiplier = 10
        case 180..<365:
            multiplier = 6
        default:
            multiplier = 4
        }
        return min(Int(Double(maxSegments) * multiplier), 300_000)
    }

    private func traceTopLimit(maxSegments: Int, spanDays: Int) -> Int {
        let topRatio: Double
        switch spanDays {
        case 0..<60:
            topRatio = 0.55
        case 60..<180:
            topRatio = 0.45
        default:
            topRatio = 0.3
        }
        let rawTop = Int(Double(maxSegments) * topRatio)
        return max(200, min(maxSegments, rawTop))
    }

    private struct TraceBinKey: Hashable {
        let latBin: Int
        let lonBin: Int
        let prevLatBin: Int
        let prevLonBin: Int
    }

    private func normalizedTraceWindow(from: Date, to: Date) -> (from: Date, to: Date, spanDays: Int) {
        let calendar = Calendar.current
        let spanDays = max(1, calendar.dateComponents([.day], from: from, to: to).day ?? 0)
        let normalizedSpan = TraceCacheKey.normalizedSpanDays(spanDays)
        let anchorTo = calendar.startOfDay(for: to)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: anchorTo) ?? to
        let anchorFrom = calendar.date(byAdding: .day, value: -(normalizedSpan - 1), to: endOfDay) ?? from
        return (anchorFrom, endOfDay, normalizedSpan)
    }

    private func traceStorageMaxSegments(maxSegments: Int, spanDays: Int) -> Int {
        guard spanDays >= 180 else { return maxSegments }
        return maxSegments * 3
    }

    private func traceGridScales(gridMeters: Double, referenceLat: Double) -> (latScale: Double, lonScale: Double) {
        let metersPerDegree = 111_320.0
        let latScale = gridMeters / metersPerDegree
        let cosLat = max(0.05, cos(referenceLat * .pi / 180.0))
        let lonScale = gridMeters / (metersPerDegree * cosLat)
        return (latScale, lonScale)
    }

    private func traceBinKey(
        for segment: TraceSegment,
        gridMeters: Double,
        referenceLat: Double
    ) -> TraceBinKey {
        let scales = traceGridScales(gridMeters: gridMeters, referenceLat: referenceLat)
        let startLatBin = Int(floor(segment.startLatitude / scales.latScale))
        let startLonBin = Int(floor(segment.startLongitude / scales.lonScale))
        let endLatBin = Int(floor(segment.endLatitude / scales.latScale))
        let endLonBin = Int(floor(segment.endLongitude / scales.lonScale))
        return TraceBinKey(
            latBin: endLatBin,
            lonBin: endLonBin,
            prevLatBin: startLatBin,
            prevLonBin: startLonBin
        )
    }

    private func traceBins(
        from segments: [TraceSegment],
        gridMeters: Double,
        referenceLat: Double
    ) -> [TraceBinKey: Int] {
        var bins: [TraceBinKey: Int] = [:]
        bins.reserveCapacity(segments.count)
        for segment in segments {
            let key = traceBinKey(for: segment, gridMeters: gridMeters, referenceLat: referenceLat)
            bins[key, default: 0] += segment.count
        }
        return bins
    }

    private func mergeTraceBins(
        _ bins: inout [TraceBinKey: Int],
        segments: [TraceSegment],
        delta: Int,
        gridMeters: Double,
        referenceLat: Double
    ) {
        guard delta != 0 else { return }
        for segment in segments {
            let key = traceBinKey(for: segment, gridMeters: gridMeters, referenceLat: referenceLat)
            let value = (bins[key] ?? 0) + delta * segment.count
            if value > 0 {
                bins[key] = value
            } else {
                bins[key] = nil
            }
        }
    }

    private func traceSegmentsFromBins(
        _ bins: [TraceBinKey: Int],
        gridMeters: Double,
        referenceLat: Double,
        maxSegments: Int,
        spanDays: Int
    ) -> [TraceSegment] {
        guard !bins.isEmpty else { return [] }
        let scales = traceGridScales(gridMeters: gridMeters, referenceLat: referenceLat)
        let topLimit = traceTopLimit(maxSegments: maxSegments, spanDays: spanDays)

        let sorted = bins.sorted { $0.value > $1.value }
        let topCount = min(topLimit, sorted.count)
        var selected = Array(sorted.prefix(topCount))

        let remaining = Array(sorted.dropFirst(topCount))
        let remainingSlots = max(0, maxSegments - selected.count)
        if remainingSlots > 0 && !remaining.isEmpty {
            let slots = min(remainingSlots, remaining.count)
            for index in 0..<slots {
                let start = index * remaining.count / slots
                selected.append(remaining[start])
            }
        }

        var segments: [TraceSegment] = []
        segments.reserveCapacity(selected.count)
        for (key, count) in selected {
            let startLat = (Double(key.prevLatBin) + 0.5) * scales.latScale
            let startLon = (Double(key.prevLonBin) + 0.5) * scales.lonScale
            let endLat = (Double(key.latBin) + 0.5) * scales.latScale
            let endLon = (Double(key.lonBin) + 0.5) * scales.lonScale
            segments.append(
                TraceSegment(
                    startLatitude: startLat,
                    startLongitude: startLon,
                    endLatitude: endLat,
                    endLongitude: endLon,
                    count: count
                )
            )
        }
        return segments
    }

    private func selectTraceSegmentsForDisplay(
        _ segments: [TraceSegment],
        maxSegments: Int,
        spanDays: Int
    ) -> [TraceSegment] {
        guard segments.count > maxSegments else { return segments }
        let topLimit = traceTopLimit(maxSegments: maxSegments, spanDays: spanDays)
        let sorted = segments.sorted { $0.count > $1.count }
        let topCount = min(topLimit, sorted.count)
        var selected = Array(sorted.prefix(topCount))
        let remaining = Array(sorted.dropFirst(topCount))
        let remainingSlots = max(0, maxSegments - selected.count)
        if remainingSlots > 0 && !remaining.isEmpty {
            let slots = min(remainingSlots, remaining.count)
            for index in 0..<slots {
                let start = index * remaining.count / slots
                selected.append(remaining[start])
            }
        }
        return selected
    }

    func fetchDrivingTraceSegments(
        from: Date,
        to: Date,
        gridMeters: Double,
        maxSegments: Int
    ) async throws -> [TraceSegment] {
        let traceStart = Date()
        let cars = try await dataSource.fetchCars()
        guard let car = selectCar(from: cars) else { throw TeslaMateError.noCarsFound }
        let normalized = normalizedTraceWindow(from: from, to: to)
        let spanDays = normalized.spanDays
        let storageMaxSegments = traceStorageMaxSegments(maxSegments: maxSegments, spanDays: spanDays)

        func recordTraceFetch(segments: [TraceSegment]) {
            let duration = Date().timeIntervalSince(traceStart)
            SyncDiagnosticsStore.recordTraceFetch(
                date: Date(),
                duration: duration,
                pointCount: segments.count,
                spanDays: spanDays
            )
        }

        let cacheKey = TraceCacheKey(
            carId: car.id,
            from: normalized.from,
            to: normalized.to,
            gridMeters: gridMeters,
            maxSegments: maxSegments
        )

        if let cached = await traceCache.value(for: cacheKey) {
            if cached.covers(from: normalized.from, to: normalized.to),
               !cached.segments.isEmpty {
                let display = selectTraceSegmentsForDisplay(
                    cached.segments,
                    maxSegments: maxSegments,
                    spanDays: spanDays
                )
                recordTraceFetch(segments: display)
                if Date().timeIntervalSince(cached.timestamp) > traceRefreshTTL {
                    scheduleTraceRefresh(
                        cacheKey: cacheKey,
                        carId: car.id,
                        from: normalized.from,
                        to: normalized.to,
                        gridMeters: gridMeters,
                        maxSegments: maxSegments
                    )
                }
                return display
            }

            if let updated = try await refreshTraceCacheIncrementally(
                cached: cached,
                cacheKey: cacheKey,
                carId: car.id,
                targetFrom: normalized.from,
                targetTo: normalized.to,
                gridMeters: gridMeters,
                maxSegments: maxSegments,
                spanDays: spanDays,
                storageMaxSegments: storageMaxSegments
            ) {
                await traceCache.store(updated, for: cacheKey)
                let display = selectTraceSegmentsForDisplay(
                    updated.segments,
                    maxSegments: maxSegments,
                    spanDays: spanDays
                )
                recordTraceFetch(segments: display)
                return display
            }

            scheduleTraceRefresh(
                cacheKey: cacheKey,
                carId: car.id,
                from: normalized.from,
                to: normalized.to,
                gridMeters: gridMeters,
                maxSegments: maxSegments
            )
            let display = selectTraceSegmentsForDisplay(
                cached.segments,
                maxSegments: maxSegments,
                spanDays: spanDays
            )
            recordTraceFetch(segments: display)
            return display
        }

        let entry = try await fetchAndStoreTraceSegments(
            carId: car.id,
            cacheKey: cacheKey,
            from: normalized.from,
            to: normalized.to,
            gridMeters: gridMeters,
            storageMaxSegments: storageMaxSegments,
            spanDays: spanDays,
            referenceLat: nil,
            traceStart: traceStart
        )
        let display = selectTraceSegmentsForDisplay(
            entry.segments,
            maxSegments: maxSegments,
            spanDays: spanDays
        )
        recordTraceFetch(segments: display)
        return display
    }

    private func scheduleTraceRefresh(
        cacheKey: TraceCacheKey,
        carId: Int,
        from: Date,
        to: Date,
        gridMeters: Double,
        maxSegments: Int
    ) {
        guard activeTraceRefreshTasks[cacheKey] == nil else { return }
        let task = Task {
            await self.refreshTraceCache(
                cacheKey: cacheKey,
                carId: carId,
                from: from,
                to: to,
                gridMeters: gridMeters,
                maxSegments: maxSegments
            )
        }
        activeTraceRefreshTasks[cacheKey] = task
    }

    private func refreshTraceCache(
        cacheKey: TraceCacheKey,
        carId: Int,
        from: Date,
        to: Date,
        gridMeters: Double,
        maxSegments: Int
    ) async {
        defer { activeTraceRefreshTasks[cacheKey] = nil }
        let normalized = normalizedTraceWindow(from: from, to: to)
        let spanDays = normalized.spanDays
        let storageMaxSegments = traceStorageMaxSegments(maxSegments: maxSegments, spanDays: spanDays)

        if let cached = await traceCache.value(for: cacheKey) {
            if let updated = try? await refreshTraceCacheIncrementally(
                cached: cached,
                cacheKey: cacheKey,
                carId: carId,
                targetFrom: normalized.from,
                targetTo: normalized.to,
                gridMeters: gridMeters,
                maxSegments: maxSegments,
                spanDays: spanDays,
                storageMaxSegments: storageMaxSegments
            ) {
                await traceCache.store(updated, for: cacheKey)
                return
            }
        }

        _ = try? await fetchAndStoreTraceSegments(
            carId: carId,
            cacheKey: cacheKey,
            from: normalized.from,
            to: normalized.to,
            gridMeters: gridMeters,
            storageMaxSegments: storageMaxSegments,
            spanDays: spanDays,
            referenceLat: nil,
            traceStart: Date()
        )
    }

    private func refreshTraceCacheIncrementally(
        cached: TraceCacheEntry,
        cacheKey: TraceCacheKey,
        carId: Int,
        targetFrom: Date,
        targetTo: Date,
        gridMeters: Double,
        maxSegments: Int,
        spanDays: Int,
        storageMaxSegments: Int
    ) async throws -> TraceCacheEntry? {
        guard let referenceLat = cached.referenceLat else { return nil }
        guard let sampleStride = cached.sampleStride else { return nil }
        guard targetTo >= cached.to else { return nil }
        guard targetFrom >= cached.from else { return nil }
        guard targetFrom <= cached.to else { return nil }

        var bins = traceBins(from: cached.segments, gridMeters: gridMeters, referenceLat: referenceLat)
        let storageSegments = max(cached.storageMaxSegments, storageMaxSegments)
        let calendar = Calendar.current
        let removedDays = max(0, calendar.dateComponents([.day], from: cached.from, to: targetFrom).day ?? 0)
        let addedDays = max(0, calendar.dateComponents([.day], from: cached.to, to: targetTo).day ?? 0)
        let maxDeltaDays = max(removedDays, addedDays)
        if maxDeltaDays > 7 {
            return nil
        }

        if targetTo > cached.to {
            let sliceSpan = max(1, Calendar.current.dateComponents([.day], from: cached.to, to: targetTo).day ?? 0)
            let sampleTarget = traceSampleTarget(maxSegments: storageSegments, spanDays: sliceSpan)
            let topLimit = traceTopLimit(maxSegments: storageSegments, spanDays: sliceSpan)
            let added = try await fetchTraceSegmentsFromDB(
                carId: carId,
                from: cached.to,
                to: targetTo,
                gridMeters: gridMeters,
                maxSegments: storageSegments,
                targetSamples: sampleTarget,
                topSegments: topLimit,
                referenceLat: referenceLat,
                sampleStride: sampleStride
            )
            mergeTraceBins(
                &bins,
                segments: added.segments,
                delta: 1,
                gridMeters: gridMeters,
                referenceLat: referenceLat
            )
        }

        if targetFrom > cached.from {
            let sliceSpan = max(1, Calendar.current.dateComponents([.day], from: cached.from, to: targetFrom).day ?? 0)
            let sampleTarget = traceSampleTarget(maxSegments: storageSegments, spanDays: sliceSpan)
            let topLimit = traceTopLimit(maxSegments: storageSegments, spanDays: sliceSpan)
            let removed = try await fetchTraceSegmentsFromDB(
                carId: carId,
                from: cached.from,
                to: targetFrom,
                gridMeters: gridMeters,
                maxSegments: storageSegments,
                targetSamples: sampleTarget,
                topSegments: topLimit,
                referenceLat: referenceLat,
                sampleStride: sampleStride
            )
            mergeTraceBins(
                &bins,
                segments: removed.segments,
                delta: -1,
                gridMeters: gridMeters,
                referenceLat: referenceLat
            )
        }

        let updatedSegments = traceSegmentsFromBins(
            bins,
            gridMeters: gridMeters,
            referenceLat: referenceLat,
            maxSegments: storageSegments,
            spanDays: spanDays
        )
        return TraceCacheEntry(
            segments: updatedSegments,
            from: targetFrom,
            to: targetTo,
            timestamp: Date(),
            referenceLat: referenceLat,
            sampleStride: sampleStride,
            storageMaxSegments: storageSegments
        )
    }

    private func fetchAndStoreTraceSegments(
        carId: Int,
        cacheKey: TraceCacheKey,
        from: Date,
        to: Date,
        gridMeters: Double,
        storageMaxSegments: Int,
        spanDays: Int,
        referenceLat: Double?,
        traceStart: Date
    ) async throws -> TraceCacheEntry {
        let sampleTarget = traceSampleTarget(maxSegments: storageMaxSegments, spanDays: spanDays)
        let topLimit = traceTopLimit(maxSegments: storageMaxSegments, spanDays: spanDays)
        let result = try await fetchTraceSegmentsFromDB(
            carId: carId,
            from: from,
            to: to,
            gridMeters: gridMeters,
            maxSegments: storageMaxSegments,
            targetSamples: sampleTarget,
            topSegments: topLimit,
            referenceLat: referenceLat,
            sampleStride: nil
        )

        let entry = TraceCacheEntry(
            segments: result.segments,
            from: from,
            to: to,
            timestamp: Date(),
            referenceLat: result.referenceLat,
            sampleStride: result.sampleStride,
            storageMaxSegments: storageMaxSegments
        )
        await traceCache.store(entry, for: cacheKey)

        let duration = Date().timeIntervalSince(traceStart)
        SyncDiagnosticsStore.recordTraceFetch(
            date: Date(),
            duration: duration,
            pointCount: result.segments.count,
            spanDays: spanDays
        )
        return entry
    }

    private func fetchTraceSegmentsFromDB(
        carId: Int,
        from: Date,
        to: Date,
        gridMeters: Double,
        maxSegments: Int,
        targetSamples: Int,
        topSegments: Int,
        referenceLat: Double?,
        sampleStride: Int?
    ) async throws -> (segments: [TraceSegment], referenceLat: Double, sampleStride: Int) {
        guard let dbClient = dataSource as? TeslaMateDBClient else {
            return ([], referenceLat ?? 0.0, sampleStride ?? 1)
        }
        let result = try await dbClient.fetchDrivingTraceAggregatedSegments(
            carId: carId,
            from: from,
            to: to,
            gridMeters: gridMeters,
            maxSegments: maxSegments,
            targetSamples: targetSamples,
            topSegments: topSegments,
            referenceLatitude: referenceLat,
            sampleStrideOverride: sampleStride
        )
        return (
            segments: result.segments,
            referenceLat: result.referenceLatitude,
            sampleStride: result.sampleStride
        )
    }

    func prefetchTraceMaps() async {
        guard !isPrefetchingTrace else { return }
        isPrefetchingTrace = true
        defer { isPrefetchingTrace = false }

        let now = Date()
        if let sixMonthStart = Calendar.current.date(byAdding: .month, value: -6, to: now) {
            let gridMeters = 1_600.0
            let maxSegments = 5_200
            _ = try? await fetchDrivingTraceSegments(
                from: sixMonthStart,
                to: now,
                gridMeters: gridMeters,
                maxSegments: maxSegments
            )
        }
        if let yearStart = Calendar.current.date(byAdding: .year, value: -1, to: now) {
            let gridMeters = 1_600.0
            let maxSegments = 5_200
            _ = try? await fetchDrivingTraceSegments(
                from: yearStart,
                to: now,
                gridMeters: gridMeters,
                maxSegments: maxSegments
            )
        }
    }

    func prefetchTraceMapsLongRanges(yieldDelayNanoseconds: UInt64? = 120_000_000) async {
        guard !isPrefetchingTrace else { return }
        isPrefetchingTrace = true
        let prefetchStart = Date()
        defer {
            isPrefetchingTrace = false
            let duration = Date().timeIntervalSince(prefetchStart)
            logger.info("Trace prefetch (long ranges) finished in \(duration, privacy: .public) seconds")
        }

        let calendar = Calendar.current
        let now = Date()
        let anchor = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: anchor) ?? now

        if let sixMonthStart = calendar.date(byAdding: .day, value: -180, to: anchor) {
            let configs: [(gridMeters: Double, maxSegments: Int)] = [
                (gridMeters: 1_600, maxSegments: 5_200),
                (gridMeters: 3_200, maxSegments: 2_800)
            ]
            for config in configs {
                if Task.isCancelled { return }
                _ = try? await fetchDrivingTraceSegments(
                    from: sixMonthStart,
                    to: endOfDay,
                    gridMeters: config.gridMeters,
                    maxSegments: config.maxSegments
                )
                if let delay = yieldDelayNanoseconds, delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                } else {
                    await Task.yield()
                }
            }
        }
        if let yearStart = calendar.date(byAdding: .day, value: -365, to: anchor) {
            let configs: [(gridMeters: Double, maxSegments: Int)] = [
                (gridMeters: 1_600, maxSegments: 5_200),
                (gridMeters: 3_200, maxSegments: 2_800)
            ]
            for config in configs {
                if Task.isCancelled { return }
                _ = try? await fetchDrivingTraceSegments(
                    from: yearStart,
                    to: endOfDay,
                    gridMeters: config.gridMeters,
                    maxSegments: config.maxSegments
                )
                if let delay = yieldDelayNanoseconds, delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                } else {
                    await Task.yield()
                }
            }
        }
    }

    func prefetchLocalRouteTiles(
        from: Date? = nil,
        to: Date? = nil,
        centersLimit: Int = 2,
        spans: [MKCoordinateSpan]? = nil
    ) async {
        guard !isPrefetchingLocalRoutes else { return }
        isPrefetchingLocalRoutes = true
        defer { isPrefetchingLocalRoutes = false }

        await prefetchLocalRouteTilesInternal(
            from: from,
            to: to,
            centersLimit: centersLimit,
            spans: spans,
            yieldDelayNanoseconds: nil
        )
    }

    func prefetchLocalRouteTilesLongRanges(yieldDelayNanoseconds: UInt64? = 160_000_000) async {
        guard !isPrefetchingLocalRoutes else { return }
        isPrefetchingLocalRoutes = true
        let prefetchStart = Date()
        defer {
            isPrefetchingLocalRoutes = false
            let duration = Date().timeIntervalSince(prefetchStart)
            logger.info("Local route prefetch (long ranges) finished in \(duration, privacy: .public) seconds")
        }

        let now = Date()
        let longRangeSpans = [
            MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5),
            MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 0.25),
            MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12)
        ]

        if let sixMonthStart = Calendar.current.date(byAdding: .month, value: -6, to: now) {
            await prefetchLocalRouteTilesInternal(
                from: sixMonthStart,
                to: now,
                centersLimit: 3,
                spans: longRangeSpans,
                yieldDelayNanoseconds: yieldDelayNanoseconds
            )
        }
        if Task.isCancelled { return }
        if let yearStart = Calendar.current.date(byAdding: .year, value: -1, to: now) {
            await prefetchLocalRouteTilesInternal(
                from: yearStart,
                to: now,
                centersLimit: 3,
                spans: longRangeSpans,
                yieldDelayNanoseconds: yieldDelayNanoseconds
            )
        }
    }

    private func prefetchLocalRouteTilesInternal(
        from: Date?,
        to: Date?,
        centersLimit: Int,
        spans: [MKCoordinateSpan]?,
        yieldDelayNanoseconds: UInt64?
    ) async {
        let now = Date()
        let endDate = to ?? now
        guard let yearStart = Calendar.current.date(byAdding: .year, value: -1, to: endDate) else { return }
        let startDate = max(from ?? yearStart, yearStart)
        let spanDays = max(1, Calendar.current.dateComponents([.day], from: startDate, to: endDate).day ?? 0)
        let context = persistence.newBackgroundContext()
        var descriptor = FetchDescriptor<DriveEntity>(
            sortBy: [SortDescriptor(\.endDate, order: .reverse)]
        )
        if let preferred = preferredCarId() {
            descriptor.predicate = #Predicate {
                $0.carId == preferred
                && $0.endDate >= startDate
                && $0.endDate <= endDate
            }
        } else {
            descriptor.predicate = #Predicate {
                $0.endDate >= startDate
                && $0.endDate <= endDate
            }
        }
        descriptor.fetchLimit = 400
        let drives = (try? context.fetch(descriptor)) ?? []
        let points = drives.compactMap { drive -> CLLocationCoordinate2D? in
            guard let lat = drive.endLatitude ?? drive.startLatitude,
                  let lon = drive.endLongitude ?? drive.startLongitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard !points.isEmpty else { return }

        struct BucketKey: Hashable {
            let lat: Int
            let lon: Int
        }
        struct BucketValue {
            var count: Int
            var sumLat: Double
            var sumLon: Double
        }

        let bucketStep: Double = 0.08
        var buckets: [BucketKey: BucketValue] = [:]
        buckets.reserveCapacity(min(points.count, 120))
        for point in points {
            let latKey = Int((point.latitude / bucketStep).rounded())
            let lonKey = Int((point.longitude / bucketStep).rounded())
            let key = BucketKey(lat: latKey, lon: lonKey)
            var value = buckets[key] ?? BucketValue(count: 0, sumLat: 0.0, sumLon: 0.0)
            value.count += 1
            value.sumLat += point.latitude
            value.sumLon += point.longitude
            buckets[key] = value
        }

        let desiredCenters = max(1, centersLimit)
        let sortedBuckets = buckets.sorted { $0.value.count > $1.value.count }
        var centers: [CLLocationCoordinate2D] = []
        centers.reserveCapacity(desiredCenters)
        for (_, value) in sortedBuckets.prefix(desiredCenters) {
            let lat = value.sumLat / Double(max(1, value.count))
            let lon = value.sumLon / Double(max(1, value.count))
            centers.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
        if centers.isEmpty, let fallback = points.first {
            centers = [fallback]
        }

        let targetSpans = spans ?? [
            MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5),
            MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2),
            MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        ]

        for center in centers {
            for span in targetSpans {
                if Task.isCancelled { return }
                let region = MKCoordinateRegion(center: center, span: span)
                let bounds = LocalRouteConfig.bounds(for: region).clamped()
                let config = LocalRouteConfig.renderConfig(
                    for: span,
                    spanDays: spanDays,
                    quality: .full
                )
                let regionKey = LocalRouteConfig.regionKey(for: region)
                let cacheKey = LocalRouteConfig.cacheKey(for: regionKey)
                _ = try? await fetchLocalRouteRender(
                    from: startDate,
                    to: endDate,
                    bounds: bounds,
                    maxDrives: config.maxDrives,
                    maxPoints: config.maxPoints,
                    regionKey: cacheKey,
                    minDistanceMeters: config.minDistanceMeters
                )
                if let delay = yieldDelayNanoseconds {
                    try? await Task.sleep(nanoseconds: delay)
                } else {
                    await Task.yield()
                }
            }
        }
    }

    func prefetchLocalRouteTilesWarmup(from: Date? = nil, to: Date? = nil) async {
        await prefetchLocalRouteTiles(
            from: from,
            to: to,
            centersLimit: 1,
            spans: [
                MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5),
                MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)
            ]
        )
    }

    // MARK: - Hotspot + Corridor Prefetch

    private func canRunHotspotPrefetch() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { return false }
        if let footprint = currentMemoryFootprintMB(), footprint > 1700 {
            return false
        }
        return true
    }

    private func canRunEnhancedHotspotAnalysis() -> Bool {
        guard canRunHotspotPrefetch() else { return false }
        if let footprint = currentMemoryFootprintMB(), footprint > 1500 {
            return false
        }
        return true
    }

    func prefetchHotspotTilesFromCache(
        from: Date,
        to: Date,
        yieldDelayNanoseconds: UInt64? = 120_000_000
    ) async {
        guard UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") else { return }
        guard canRunHotspotPrefetch() else { return }
        let now = Date().timeIntervalSince1970
        guard let cached = loadHotspotAnalysis(),
              now - cached.createdAt < hotspotAnalysisTTL else {
            return
        }
        await prefetchLocalRouteTilesForHotspotAnalysis(
            cached,
            from: from,
            to: to,
            yieldDelayNanoseconds: yieldDelayNanoseconds
        )
    }

    func prefetchHotspotCaches(from: Date, to: Date, force: Bool = false, useEnhancedFeatures: Bool = false) async {
        logger.info("🟢 prefetchHotspotCaches START - enhanced: \(useEnhancedFeatures), force: \(force)")
        guard UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") else {
            logger.info("⚠️ Skipping hotspot prefetch during onboarding")
            return
        }
        if useEnhancedFeatures, !canRunEnhancedHotspotAnalysis() {
            logger.info("⚠️ Skipping enhanced hotspot analysis due to device constraints")
            return
        }
        guard !isPrefetchingHotspots else {
            logger.info("⚠️ Already prefetching hotspots, skipping")
            return
        }
        isPrefetchingHotspots = true
        let prefetchStart = Date()
        defer {
            isPrefetchingHotspots = false
            let duration = Date().timeIntervalSince(prefetchStart)
            logger.info("🟢 prefetchHotspotCaches FINISHED in \(duration, privacy: .public) seconds")
        }

        let now = Date().timeIntervalSince1970
        if !force, let cached = loadHotspotAnalysis(),
           now - cached.createdAt < hotspotAnalysisTTL {
            logger.info("🟢 Using cached hotspot analysis")
            await prefetchLocalRouteTilesForHotspotAnalysis(
                cached,
                from: from,
                to: to,
                yieldDelayNanoseconds: nil
            )
            return
        }

        logger.info("🟢 Calling analyzeHotspots...")
        guard let analysis = await analyzeHotspots(from: from, to: to, useEnhancedFeatures: useEnhancedFeatures) else {
            logger.info("⚠️ analyzeHotspots returned nil")
            return
        }
        logger.info("🟢 analyzeHotspots complete, storing and prefetching tiles...")
        storeHotspotAnalysis(analysis)
        await prefetchLocalRouteTilesForHotspotAnalysis(
            analysis,
            from: from,
            to: to,
            yieldDelayNanoseconds: nil
        )
    }

    /// Background cache warmup for overnight charging
    /// Called by BGTaskScheduler at 2 AM when device is charging
    func performBackgroundCacheWarmup() async {
        logger.info("Starting background cache warmup")
        let start = Date()

        // 1. Incremental sync (fetch new drives since last sync)
        do {
            try await syncRecentData()
        } catch {
            logger.error("Background sync failed: \(error.localizedDescription)")
        }

        // 2. Refresh trace maps if > 48 hours old
        let lastTraceRefresh = UserDefaults.standard.double(forKey: "lastBackgroundTraceRefresh")
        let now = Date().timeIntervalSince1970
        if now - lastTraceRefresh > 172800 { // 48 hours
            await prefetchTraceMapsLongRanges(yieldDelayNanoseconds: nil)
            UserDefaults.standard.set(now, forKey: "lastBackgroundTraceRefresh")
        }

        // 3. Update hotspot analysis with enhanced ML features (background only)
        let historyStart = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        if UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
            if canRunEnhancedHotspotAnalysis() {
                await prefetchHotspotCaches(from: historyStart, to: Date(), force: false, useEnhancedFeatures: true)
            } else {
                await prefetchHotspotTilesFromCache(from: historyStart, to: Date(), yieldDelayNanoseconds: nil)
            }
        } else {
            logger.info("Skipping hotspot prefetch during onboarding")
        }

        // 4. Prefetch route corridors at medium detail
        await prefetchLocalRouteTilesLongRanges(yieldDelayNanoseconds: nil)

        let duration = Date().timeIntervalSince(start)
        logger.info("Background cache warmup completed in \(duration, privacy: .public) seconds")
    }

    /// PHASE 4: Time-based smart prefetch - prefetches routes based on typical usage patterns
    /// Called when app becomes active to prefetch likely destinations
    func performSmartTimePrefetch() async {
        guard let analysis = loadHotspotAnalysis() else {
            logger.info("No hotspot analysis available for smart prefetch")
            return
        }

        let now = Date()
        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .weekday], from: now)
        guard let hour = components.hour, let weekday = components.weekday else { return }

        let isWeekday = weekday >= 2 && weekday <= 6 // Mon-Fri
        var targetHotspots: [Hotspot] = []

        // Morning: 6-9 AM on weekdays → prefetch work locations
        if isWeekday && hour >= 6 && hour < 9 {
            targetHotspots = analysis.hotspots.filter { $0.type == .work }
            if !targetHotspots.isEmpty {
                logger.info("Smart prefetch: Morning commute - prefetching \(targetHotspots.count) work locations")
            }
        }
        // Evening: 5-8 PM any day → prefetch home locations
        else if hour >= 17 && hour < 20 {
            targetHotspots = analysis.hotspots.filter { $0.type == .home }
            if !targetHotspots.isEmpty {
                logger.info("Smart prefetch: Evening commute - prefetching \(targetHotspots.count) home locations")
            }
        }
        // Other times: prefetch frequent locations for variety
        else {
            targetHotspots = analysis.hotspots.filter { $0.type == .frequent }
            if !targetHotspots.isEmpty {
                logger.info("Smart prefetch: General time - prefetching \(targetHotspots.count) frequent locations")
            }
        }

        guard !targetHotspots.isEmpty else { return }

        // Build regions for targeted hotspots with their priority spans
        var regions: [MKCoordinateRegion] = []
        for hotspot in targetHotspots {
            let spans = prioritySpansForHotspot(hotspot)
            for span in spans {
                regions.append(MKCoordinateRegion(center: hotspot.coordinate, span: span))
            }
        }

        // Prefetch targeted regions
        let historyStart = calendar.date(byAdding: .month, value: -6, to: now) ?? now
        await prefetchLocalRouteTilesForRegions(
            regions,
            from: historyStart,
            to: now,
            yieldDelayNanoseconds: 100_000_000  // 100ms delay between chunks
        )

        logger.info("Smart prefetch completed for \(targetHotspots.count) hotspots")
    }

    private func analyzeHotspots(from: Date, to: Date, useEnhancedFeatures: Bool = false) async -> HotspotAnalysis? {
        logger.info("🔍 analyzeHotspots START - useEnhancedFeatures: \(useEnhancedFeatures)")

        let context = persistence.newBackgroundContext()
        var descriptor = FetchDescriptor<DriveEntity>(
            sortBy: [SortDescriptor(\.endDate, order: .reverse)]
        )
        if let preferred = preferredCarId() {
            descriptor.predicate = #Predicate {
                $0.carId == preferred
                && $0.endDate >= from
                && $0.endDate <= to
            }
        } else {
            descriptor.predicate = #Predicate {
                $0.endDate >= from
                && $0.endDate <= to
            }
        }

        logger.info("🔍 Fetching drives from database...")
        let drives: [DriveEntity] = (try? context.fetch(descriptor)) ?? []
        logger.info("🔍 Fetched \(drives.count) drives")
        guard !drives.isEmpty else { return nil }

        // FAST PATH SAFETY: If too many drives and using fast path, limit to recent subset
        let processableDrives: [DriveEntity]
        if !useEnhancedFeatures && drives.count > 800 {
            processableDrives = Array(drives.prefix(800))
            logger.info("🔍 FAST PATH: Limited to 800 most recent drives (from \(drives.count))")
        } else {
            processableDrives = drives
        }

        logger.info("🔍 Building \(processableDrives.count) point data structures...")
        var points: [HotspotPoint] = []
        points.reserveCapacity(processableDrives.count * 2)
        var driveSummaries: [HotspotDrive] = []

        // Only build drive summaries if using enhanced features (needed for temporal analysis)
        if useEnhancedFeatures {
            driveSummaries.reserveCapacity(processableDrives.count)
        }

        for (index, drive) in processableDrives.enumerated() {
            if Task.isCancelled { return nil }
            if index % 500 == 0 {
                logger.info("🔍 Processing drive \(index)/\(processableDrives.count)...")
            }
            let startTime = drive.startDate.timeIntervalSince1970
            let endTime = drive.endDate.timeIntervalSince1970
            if let lat = drive.startLatitude, let lon = drive.startLongitude {
                points.append(HotspotPoint(latitude: lat, longitude: lon, timestamp: startTime, isStart: true))
            }
            if let lat = drive.endLatitude, let lon = drive.endLongitude {
                points.append(HotspotPoint(latitude: lat, longitude: lon, timestamp: endTime, isStart: false))
            }

            // Only build drive summaries if using enhanced features
            if useEnhancedFeatures {
                let durationMinutes = Int(drive.endDate.timeIntervalSince(drive.startDate) / 60.0)
                driveSummaries.append(
                    HotspotDrive(
                        startLatitude: drive.startLatitude,
                        startLongitude: drive.startLongitude,
                        endLatitude: drive.endLatitude,
                        endLongitude: drive.endLongitude,
                        startDate: drive.startDate,
                        endDate: drive.endDate,
                        durationMinutes: durationMinutes
                    )
                )
            }
        }

        logger.info("🔍 Built \(points.count) points, computing bins...")
        guard !points.isEmpty else { return nil }
        let referenceLat = points.map(\.latitude).reduce(0.0, +) / Double(points.count)
        let gridMeters = 350.0
        let scales = traceGridScales(gridMeters: gridMeters, referenceLat: referenceLat)

        logger.info("🔍 Building hotspot bins (detached task)...")
        let bins = await Task.detached(priority: .utility) { () -> [HotspotBinKey: HotspotBin] in
            Self.buildHotspotBins(points: points, latScale: scales.latScale, lonScale: scales.lonScale)
        }.value

        logger.info("🔍 Built \(bins.count) bins")
        guard !bins.isEmpty else { return nil }

        let now = Date().timeIntervalSince1970
        let oldest = points.map(\.timestamp).min() ?? now
        let ageRange = max(1.0, now - oldest)

        // PHASE 4: Conditional enhanced features based on useEnhancedFeatures flag
        logger.info("🔍 Starting feature extraction (enhanced: \(useEnhancedFeatures))...")

        // FAST PATH OPTIMIZATION: Pre-filter bins to reduce processing load
        var binArray: [(HotspotBinKey, HotspotBin)] = Array(bins)
        if !useEnhancedFeatures {
            // For onboarding, only process bins with >3 visits to reduce load
            let originalCount = binArray.count
            binArray = binArray.filter { $0.1.count > 3 }
            logger.info("🔍 FAST PATH: Pre-filtered \(originalCount) bins → \(binArray.count) bins (>3 visits)")

            // Hard limit to top 40 bins by visit count for safety
            if binArray.count > 40 {
                binArray = binArray.sorted { $0.1.count > $1.1.count }.prefix(40).map { $0 }
                logger.info("🔍 FAST PATH: Limited to top 40 bins by visit count")
            }
        }

        var candidates: [HotspotCandidate] = []
        candidates.reserveCapacity(binArray.count)
        var featureRows: [[Float]] = []
        featureRows.reserveCapacity(binArray.count)

        logger.info("🔍 Computing basic features for \(binArray.count) bins...")
        // Compute basic features for all bins first
        for (_, bin) in binArray {
            if Task.isCancelled { return nil }
            let count = max(1, bin.count)
            let centerLat = bin.sumLat / Double(count)
            let centerLon = bin.sumLon / Double(count)
            let recency = 1.0 - min(1.0, (now - bin.lastSeen) / ageRange)
            let startRatio = Double(bin.startCount) / Double(count)
            let endRatio = 1.0 - startRatio
            let logCount = log(Double(count) + 1.0)

            // Basic 4 features (always computed)
            let basicFeatures: [Float] = [
                Float(logCount),
                Float(recency),
                Float(startRatio),
                Float(endRatio)
            ]

            candidates.append(
                HotspotCandidate(
                    latitude: centerLat,
                    longitude: centerLon,
                    count: count,
                    startRatio: startRatio
                )
            )
            featureRows.append(basicFeatures)
        }

        // FAST PATH: If not using enhanced features, score with basic 4 features and return
        if !useEnhancedFeatures {
            logger.info("🔍 FAST PATH: Scoring \(candidates.count) candidates with basic features...")
            let basicWeights: [Float] = [0.65, 0.25, 0.05, 0.05]
            let basicBias: Float = -0.1
            let scores = featureRows.map { row -> Float in
                var total: Float = basicBias
                for (index, value) in row.enumerated() where index < basicWeights.count {
                    total += value * basicWeights[index]
                }
                let denom = 1.0 + exp(-Double(total))
                return Float(1.0 / denom)
            }

            logger.info("🔍 FAST PATH: Sorting \(scores.count) candidates...")
            let candidatesWithScoresAndFeatures = zip(zip(candidates, scores), featureRows).map {
                (candidateAndScore, features) -> (HotspotCandidate, Float, [Float]) in
                return (candidateAndScore.0, candidateAndScore.1, features)
            }
            let sorted = candidatesWithScoresAndFeatures.sorted { $0.1 > $1.1 }

            logger.info("🔍 FAST PATH: Building hotspot list...")
            var hotspots: [Hotspot] = []
            hotspots.reserveCapacity(10)
            let minSeparationMeters: Double = 900
            for (candidate, score, features) in sorted {
                if Task.isCancelled { return nil }
                let coordinate = CLLocationCoordinate2D(latitude: candidate.latitude, longitude: candidate.longitude)
                let point = MKMapPoint(coordinate)
                if hotspots.contains(where: { existing in
                    point.distance(to: MKMapPoint(existing.coordinate)) < minSeparationMeters
                }) {
                    continue
                }

                // Use occasional type for basic scoring (no classification)
                hotspots.append(
                    Hotspot(
                        latitude: candidate.latitude,
                        longitude: candidate.longitude,
                        score: Double(score),
                        count: candidate.count,
                        startRatio: candidate.startRatio,
                        type: .occasional,
                        features: features
                    )
                )
                if hotspots.count == 10 { break }
            }

            guard !hotspots.isEmpty else { return nil }
            // Skip expensive corridor computation during onboarding (fast path)
            logger.info("🔍 FAST PATH: Complete! Returning \(hotspots.count) hotspots")
            return HotspotAnalysis(createdAt: now, hotspots: hotspots, corridors: [])
        }

        logger.info("🔍 ENHANCED PATH: Starting two-pass ML scoring...")
        // ENHANCED PATH: Two-pass scoring with ML features (background only)
        // Score with basic features first to filter
        let basicWeights: [Float] = [0.65, 0.25, 0.05, 0.05]
        let basicBias: Float = -0.1
        let basicScores = featureRows.map { row -> Float in
            var total: Float = basicBias
            for (index, value) in row.enumerated() where index < basicWeights.count {
                total += value * basicWeights[index]
            }
            let denom = 1.0 + exp(-Double(total))
            return Float(1.0 / denom)
        }

        // Get top 30 candidates for detailed analysis
        let topCandidateCount = min(30, candidates.count)
        let candidatesWithBasicScores = zip(zip(candidates.indices, candidates), basicScores).map {
            (indexAndCandidate, score) -> (Int, HotspotCandidate, Float) in
            return (indexAndCandidate.0, indexAndCandidate.1, score)
        }
        let sortedBasic = candidatesWithBasicScores.sorted { $0.2 > $1.2 }
        let topCandidates = Array(sortedBasic.prefix(topCandidateCount))

        // Compute enhanced features only for top 30
        var enhancedCandidates: [(HotspotCandidate, [Float])] = []
        enhancedCandidates.reserveCapacity(topCandidates.count)

        // CRITICAL FIX: Limit drives to most recent 500 to avoid O(N²) explosion
        // (30 bins × 1500 drives = 45K iterations was causing crash)
        let limitedDrives = Array(driveSummaries.prefix(500))
        logger.info("🔍 ENHANCED PATH: Using \(limitedDrives.count) most recent drives for feature extraction")

        for (index, candidate, _) in topCandidates {
            if Task.isCancelled { return nil }
            guard index < binArray.count else { continue }
            let (_, bin) = binArray[index]

            let count = max(1, bin.count)
            let centerLat = bin.sumLat / Double(count)
            let centerLon = bin.sumLon / Double(count)

            let enhancedFeatures = extractEnhancedFeatures(
                bin: bin,
                centerLat: centerLat,
                centerLon: centerLon,
                drives: limitedDrives,
                now: now,
                ageRange: ageRange,
                allBins: bins
            )

            enhancedCandidates.append((candidate, enhancedFeatures))
        }

        // Score with full 15 features
        let enhancedFeatureRows = enhancedCandidates.map { $0.1 }
        let enhancedScores = scoreHotspotCandidates(enhancedFeatureRows)

        let candidatesWithScoresAndFeatures = zip(zip(enhancedCandidates.map { $0.0 }, enhancedScores), enhancedFeatureRows).map {
            (candidateAndScore, features) -> (HotspotCandidate, Float, [Float]) in
            return (candidateAndScore.0, candidateAndScore.1, features)
        }
        let sorted = candidatesWithScoresAndFeatures.sorted { $0.1 > $1.1 }

        var hotspots: [Hotspot] = []
        // OPTIMIZED: Increased from 3 → 10 hotspots for better coverage
        hotspots.reserveCapacity(10)
        let minSeparationMeters: Double = 900
        for (candidate, score, features) in sorted {
            if Task.isCancelled { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: candidate.latitude, longitude: candidate.longitude)
            let point = MKMapPoint(coordinate)
            if hotspots.contains(where: { existing in
                point.distance(to: MKMapPoint(existing.coordinate)) < minSeparationMeters
            }) {
                continue
            }

            // Classify hotspot type based on enhanced features
            let hotspotType = classifyHotspot(features: features)

            hotspots.append(
                Hotspot(
                    latitude: candidate.latitude,
                    longitude: candidate.longitude,
                    score: Double(score),
                    count: candidate.count,
                    startRatio: candidate.startRatio,
                    type: hotspotType,
                    features: features
                )
            )
            // OPTIMIZED: Stop at 10 hotspots instead of 3
            if hotspots.count == 10 { break }
        }

        guard !hotspots.isEmpty else { return nil }

        let corridors = computeHotspotCorridors(drives: driveSummaries, hotspots: hotspots)
        return HotspotAnalysis(
            createdAt: now,
            hotspots: hotspots,
            corridors: corridors
        )
    }

    /// Extract 15 enhanced ML features for a hotspot candidate
    private nonisolated func extractEnhancedFeatures(
        bin: HotspotBin,
        centerLat: Double,
        centerLon: Double,
        drives: [HotspotDrive],
        now: TimeInterval,
        ageRange: TimeInterval,
        allBins: [HotspotBinKey: HotspotBin]
    ) -> [Float] {
        let count = max(1, bin.count)
        let recency = 1.0 - min(1.0, (now - bin.lastSeen) / ageRange)
        let startRatio = Double(bin.startCount) / Double(count)
        let endRatio = 1.0 - startRatio
        let logCount = log(Double(count) + 1.0)

        // Filter drives that start or end at this hotspot (within 950m)
        let radiusMeters: Double = 950.0
        let hotspotPoint = MKMapPoint(CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon))
        var nightVisits = 0
        var weekdayMorningDepartures = 0
        var weekdayEveningArrivals = 0
        var weekendVisits = 0
        var totalDwellMinutes: Double = 0
        var visitTimes: [TimeInterval] = []
        var tripDurations: [Double] = []

        let calendar = Calendar.current
        for drive in drives {
            guard let startLat = drive.startLatitude, let startLon = drive.startLongitude,
                  let endLat = drive.endLatitude, let endLon = drive.endLongitude else { continue }

            let startPoint = MKMapPoint(CLLocationCoordinate2D(latitude: startLat, longitude: startLon))
            let endPoint = MKMapPoint(CLLocationCoordinate2D(latitude: endLat, longitude: endLon))
            let startsHere = hotspotPoint.distance(to: startPoint) < radiusMeters
            let endsHere = hotspotPoint.distance(to: endPoint) < radiusMeters

            if !startsHere && !endsHere { continue }

            let driveDate = drive.startDate
            let components = calendar.dateComponents([.hour, .weekday], from: driveDate)
            let hour = components.hour ?? 0
            let weekday = components.weekday ?? 1  // 1 = Sunday, 7 = Saturday

            // Night visits (10 PM - 6 AM)
            if hour >= 22 || hour < 6 {
                nightVisits += 1
            }

            // Weekday patterns (Mon-Fri = weekday 2-6)
            let isWeekday = weekday >= 2 && weekday <= 6
            if isWeekday {
                if startsHere && hour >= 6 && hour < 9 {
                    weekdayMorningDepartures += 1
                }
                if endsHere && hour >= 17 && hour < 20 {
                    weekdayEveningArrivals += 1
                }
            }

            // Weekend visits (Sat-Sun = weekday 1 or 7)
            if weekday == 1 || weekday == 7 {
                weekendVisits += 1
            }

            // Dwell time tracking
            if startsHere || endsHere {
                totalDwellMinutes += Double(drive.durationMinutes)
                visitTimes.append(drive.startDate.timeIntervalSince1970)
                tripDurations.append(Double(drive.durationMinutes))
            }
        }

        // Feature 5: Dwell time (normalized, capped at 8 hours = 480 min)
        let avgDwellMinutes = visitTimes.isEmpty ? 0 : totalDwellMinutes / Double(visitTimes.count)
        let dwellFeature = Float(min(1.0, avgDwellMinutes / 480.0))

        // Feature 6: Night ratio
        let nightRatio = Float(Double(nightVisits) / Double(max(1, visitTimes.count)))

        // Feature 7: Morning departure ratio
        let morningDepartureRatio = Float(Double(weekdayMorningDepartures) / Double(max(1, visitTimes.count)))

        // Feature 8: Evening arrival ratio
        let eveningArrivalRatio = Float(Double(weekdayEveningArrivals) / Double(max(1, visitTimes.count)))

        // Feature 9: Weekend ratio
        let weekendRatio = Float(Double(weekendVisits) / Double(max(1, visitTimes.count)))

        // Feature 10: Frequency (visits per day, normalized to 0-1, capped at 5 visits/day)
        let daysSpanned = max(1.0, ageRange / 86400.0)
        let visitsPerDay = Double(count) / daysSpanned
        let frequencyFeature = Float(min(1.0, visitsPerDay / 5.0))

        // Feature 11: Regularity score (inverse of time variance between visits)
        var regularityScore: Float = 0.0
        if visitTimes.count >= 2 {
            let sortedTimes = visitTimes.sorted()
            var intervals: [TimeInterval] = []
            for i in 1..<sortedTimes.count {
                intervals.append(sortedTimes[i] - sortedTimes[i-1])
            }
            let meanInterval = intervals.reduce(0, +) / Double(intervals.count)
            let variance = intervals.map { pow($0 - meanInterval, 2) }.reduce(0, +) / Double(intervals.count)
            let stdDev = sqrt(variance)
            // Lower variance = more regular = higher score
            regularityScore = Float(1.0 / (1.0 + stdDev / 86400.0))  // Normalize by 1 day
        }

        // Feature 12: Nearby density (number of other bins within 2km)
        var nearbyCount = 0
        for (_, otherBin) in allBins {
            let otherLat = otherBin.sumLat / Double(max(1, otherBin.count))
            let otherLon = otherBin.sumLon / Double(max(1, otherBin.count))
            if otherLat == centerLat && otherLon == centerLon { continue }
            let otherPoint = MKMapPoint(CLLocationCoordinate2D(latitude: otherLat, longitude: otherLon))
            if hotspotPoint.distance(to: otherPoint) < 2000 {
                nearbyCount += 1
            }
        }
        let nearbyDensity = Float(min(1.0, Double(nearbyCount) / 10.0))  // Cap at 10 nearby bins

        // Feature 13: Isolation score (inverse of distance to nearest bin)
        var minDistance: Double = Double.greatestFiniteMagnitude
        for (_, otherBin) in allBins {
            let otherLat = otherBin.sumLat / Double(max(1, otherBin.count))
            let otherLon = otherBin.sumLon / Double(max(1, otherBin.count))
            if otherLat == centerLat && otherLon == centerLon { continue }
            let otherPoint = MKMapPoint(CLLocationCoordinate2D(latitude: otherLat, longitude: otherLon))
            let distance = hotspotPoint.distance(to: otherPoint)
            minDistance = min(minDistance, distance)
        }
        let isolationScore = Float(min(1.0, minDistance / 5000.0))  // Normalize to 5km

        // Feature 14: Distance from top location (normalized to 10 km)
        let distanceFeature: Float = {
            guard let topBin = allBins.values.max(by: { $0.count < $1.count }) else { return 0.0 }
            let topLat = topBin.sumLat / Double(max(1, topBin.count))
            let topLon = topBin.sumLon / Double(max(1, topBin.count))
            let topPoint = MKMapPoint(CLLocationCoordinate2D(latitude: topLat, longitude: topLon))
            let distanceToTop = hotspotPoint.distance(to: topPoint)
            return Float(min(1.0, distanceToTop / 10_000.0))
        }()

        // Feature 15: Trip duration variance
        var tripDurationVariance: Float = 0.0
        if tripDurations.count >= 2 {
            let meanDuration = tripDurations.reduce(0, +) / Double(tripDurations.count)
            let variance = tripDurations.map { pow($0 - meanDuration, 2) }.reduce(0, +) / Double(tripDurations.count)
            // Lower variance = more consistent = higher score
            tripDurationVariance = Float(1.0 / (1.0 + sqrt(variance) / 60.0))  // Normalize by 1 hour
        }

        return [
            Float(logCount),           // 1
            Float(recency),            // 2
            Float(startRatio),         // 3
            Float(endRatio),           // 4
            dwellFeature,              // 5
            nightRatio,                // 6
            morningDepartureRatio,     // 7
            eveningArrivalRatio,       // 8
            weekendRatio,              // 9
            frequencyFeature,          // 10
            regularityScore,           // 11
            nearbyDensity,             // 12
            isolationScore,            // 13
            distanceFeature,           // 14
            tripDurationVariance       // 15
        ]
    }

    /// Classify hotspot type based on feature values
    private nonisolated func classifyHotspot(features: [Float]) -> HotspotType {
        guard features.count >= 15 else { return .occasional }

        let dwellFeature = features[4]
        let nightRatio = features[5]
        let morningDepartureRatio = features[6]
        let eveningArrivalRatio = features[7]
        let weekendRatio = features[8]
        let frequencyFeature = features[9]

        // Home: High dwell + night visits + weekend presence
        if dwellFeature > 0.6 && nightRatio > 0.3 && weekendRatio > 0.2 {
            return .home
        }

        // Work: Weekday morning departures + evening arrivals
        if morningDepartureRatio > 0.2 && eveningArrivalRatio > 0.2 && weekendRatio < 0.3 {
            return .work
        }

        // Frequent: High visit frequency but doesn't match home/work pattern
        if frequencyFeature > 0.5 {
            return .frequent
        }

        return .occasional
    }

    private func scoreHotspotCandidates(_ features: [[Float]]) -> [Float] {
        guard let featureCount = features.first?.count, featureCount > 0 else { return [] }
        // UPDATED: 15 weights for enhanced features (was 4)
        let weights: [Float] = [
            0.35,  // logCount - visit count importance
            0.15,  // recency - recent visits matter
            0.05,  // startRatio
            0.05,  // endRatio
            0.10,  // dwellFeature - time spent at location
            0.08,  // nightRatio - home indicator
            0.06,  // morningDepartureRatio - work indicator
            0.06,  // eveningArrivalRatio - work indicator
            0.03,  // weekendRatio - home vs work
            0.08,  // frequencyFeature - how often visited
            0.05,  // regularityScore - routine indicator
            -0.02, // nearbyDensity - negative: prefer isolated spots
            0.03,  // isolationScore
            0.02,  // distanceFeature
            0.04   // tripDurationVariance - consistent trip lengths
        ]
        let bias: Float = -0.1

        func cpuScores() -> [Float] {
            return features.map { row in
                var total: Float = bias
                for (index, value) in row.enumerated() where index < weights.count {
                    total += value * weights[index]
                }
                let denom = 1.0 + exp(-Double(total))
                return Float(1.0 / denom)
            }
        }

        guard weights.count == featureCount,
              let mtlDevice = MTLCreateSystemDefaultDevice() else {
            return cpuScores()
        }
        let graphDevice = MPSGraphDevice(mtlDevice: mtlDevice)

        let flattened = features.flatMap { $0 }
        let inputShape = [NSNumber(value: features.count), NSNumber(value: featureCount)]
        let weightShape = [NSNumber(value: featureCount), NSNumber(value: 1)]
        let biasShape = [NSNumber(value: 1)]

        let inputData = flattened.withUnsafeBytes { Data($0) }
        let weightData = weights.withUnsafeBytes { Data($0) }
        let biasData = [bias].withUnsafeBytes { Data($0) }

        let graph = MPSGraph()
        let inputTensor = graph.placeholder(shape: inputShape, dataType: .float32, name: nil)
        let weightTensor = graph.constant(weightData, shape: weightShape, dataType: .float32)
        let biasTensor = graph.constant(biasData, shape: biasShape, dataType: .float32)
        let matmul = graph.matrixMultiplication(primary: inputTensor, secondary: weightTensor, name: nil)
        let logits = graph.addition(matmul, biasTensor, name: nil)
        let outputTensor = graph.sigmoid(with: logits, name: nil)

        let inputTensorData = MPSGraphTensorData(
            device: graphDevice,
            data: inputData,
            shape: inputShape,
            dataType: .float32
        )

        let results = graph.run(
            feeds: [inputTensor: inputTensorData],
            targetTensors: [outputTensor],
            targetOperations: []
        )

        guard let outputData = results[outputTensor] else { return cpuScores() }
        let outputArray = outputData.mpsndarray()
        var scores = [Float](repeating: 0, count: features.count)
        scores.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            outputArray.readBytes(baseAddress, strideBytes: nil)
        }
        return scores
    }

    private func computeHotspotCorridors(
        drives: [HotspotDrive],
        hotspots: [Hotspot]
    ) -> [HotspotCorridor] {
        guard hotspots.count >= 2 else { return [] }
        let hotspotPoints = hotspots.map { MKMapPoint($0.coordinate) }
        let radiusMeters: Double = 950

        struct PairKey: Hashable {
            let a: Int
            let b: Int
        }
        var counts: [PairKey: Int] = [:]

        for drive in drives {
            if Task.isCancelled { return [] }
            guard let startLat = drive.startLatitude,
                  let startLon = drive.startLongitude,
                  let endLat = drive.endLatitude,
                  let endLon = drive.endLongitude else { continue }

            let startIndex = nearestHotspotIndex(
                point: MKMapPoint(CLLocationCoordinate2D(latitude: startLat, longitude: startLon)),
                hotspots: hotspotPoints,
                maxDistance: radiusMeters
            )
            let endIndex = nearestHotspotIndex(
                point: MKMapPoint(CLLocationCoordinate2D(latitude: endLat, longitude: endLon)),
                hotspots: hotspotPoints,
                maxDistance: radiusMeters
            )

            guard let fromIndex = startIndex,
                  let toIndex = endIndex,
                  fromIndex != toIndex else { continue }
            let key = PairKey(a: min(fromIndex, toIndex), b: max(fromIndex, toIndex))
            counts[key, default: 0] += 1
        }

        // OPTIMIZED: Increased from 3 → 5 corridors for better route coverage
        let sorted = counts.sorted { $0.value > $1.value }.prefix(5)
        var corridors: [HotspotCorridor] = []
        corridors.reserveCapacity(sorted.count)

        for (key, count) in sorted {
            let from = hotspots[key.a]
            let to = hotspots[key.b]
            let region = corridorRegion(from: from.coordinate, to: to.coordinate)
            corridors.append(
                HotspotCorridor(
                    fromIndex: key.a,
                    toIndex: key.b,
                    count: count,
                    centerLat: region.center.latitude,
                    centerLon: region.center.longitude,
                    spanLat: region.span.latitudeDelta,
                    spanLon: region.span.longitudeDelta
                )
            )
        }
        return corridors
    }

    private func nearestHotspotIndex(
        point: MKMapPoint,
        hotspots: [MKMapPoint],
        maxDistance: Double
    ) -> Int? {
        var bestIndex: Int?
        var bestDistance = maxDistance
        for (index, hotspot) in hotspots.enumerated() {
            let distance = point.distance(to: hotspot)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func corridorRegion(
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> MKCoordinateRegion {
        let a = MKMapPoint(from)
        let b = MKMapPoint(to)
        let minX = min(a.x, b.x)
        let minY = min(a.y, b.y)
        let maxX = max(a.x, b.x)
        let maxY = max(a.y, b.y)
        var rect = MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let minSide = max(10_000.0, max(rect.size.width, rect.size.height))
        let padX = max(0.0, (minSide - rect.size.width) / 2.0)
        let padY = max(0.0, (minSide - rect.size.height) / 2.0)
        rect = rect.insetBy(dx: -padX, dy: -padY)
        rect = rect.insetBy(dx: -rect.size.width * 0.35, dy: -rect.size.height * 0.35)
        return MKCoordinateRegion(rect)
    }

    private func prefetchLocalRouteTilesForHotspotAnalysis(
        _ analysis: HotspotAnalysis,
        from: Date,
        to: Date,
        yieldDelayNanoseconds: UInt64?
    ) async {
        var regions: [MKCoordinateRegion] = []

        // PHASE 4: Priority-based prefetching by hotspot type
        // Estimate capacity: home=6, work=4, frequent=3, occasional=2 spans + corridors
        let estimatedCapacity = analysis.hotspots.reduce(0) { count, hotspot in
            count + prioritySpansForHotspot(hotspot).count
        } + analysis.corridors.count
        regions.reserveCapacity(estimatedCapacity)

        // Add hotspot regions with priority-based zoom levels
        for hotspot in analysis.hotspots {
            let spans = prioritySpansForHotspot(hotspot)
            for span in spans {
                regions.append(MKCoordinateRegion(center: hotspot.coordinate, span: span))
            }
        }

        // Add corridor regions
        for corridor in analysis.corridors {
            let region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: corridor.centerLat, longitude: corridor.centerLon),
                span: MKCoordinateSpan(latitudeDelta: corridor.spanLat, longitudeDelta: corridor.spanLon)
            )
            regions.append(region)
        }

        await prefetchLocalRouteTilesForRegions(
            regions,
            from: from,
            to: to,
            yieldDelayNanoseconds: yieldDelayNanoseconds
        )
    }

    /// Returns priority-based zoom level spans for a hotspot based on its type
    private nonisolated func prioritySpansForHotspot(_ hotspot: Hotspot) -> [MKCoordinateSpan] {
        switch hotspot.type {
        case .home:
            // Home: 6 zoom levels (highest detail for most important location)
            return [
                MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 0.25),  // Wide area
                MKCoordinateSpan(latitudeDelta: 0.15, longitudeDelta: 0.15),  // Neighborhood
                MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08),  // Local area
                MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04),  // Street level
                MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02),  // Block level
                MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)   // Detailed
            ]
        case .work:
            // Work: 4 zoom levels (high detail for frequent weekday location)
            return [
                MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2),
                MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12),
                MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06),
                MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
            ]
        case .frequent:
            // Frequent: 3 zoom levels (medium detail for regular locations)
            return [
                MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2),
                MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12),
                MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)
            ]
        case .occasional:
            // Occasional: 2 zoom levels (basic coverage for infrequent locations)
            return [
                MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2),
                MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12)
            ]
        }
    }

    private func prefetchLocalRouteTilesForRegions(
        _ regions: [MKCoordinateRegion],
        from: Date,
        to: Date,
        yieldDelayNanoseconds: UInt64?
    ) async {
        guard !regions.isEmpty else { return }
        let spanDays = max(1, Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0)
        let maxConcurrency = 3
        var index = 0
        while index < regions.count {
            let end = min(regions.count, index + maxConcurrency)
            let chunk = Array(regions[index..<end])
            await withTaskGroup(of: Void.self) { group in
                for region in chunk {
                    group.addTask {
                        if Task.isCancelled { return }
                        let bounds = LocalRouteConfig.bounds(for: region).clamped()
                        let config = LocalRouteConfig.renderConfig(
                            for: region.span,
                            spanDays: spanDays,
                            quality: .full
                        )
                        let regionKey = LocalRouteConfig.regionKey(for: region)
                        let cacheKey = LocalRouteConfig.cacheKey(for: regionKey)
                        _ = try? await self.fetchLocalRouteRender(
                            from: from,
                            to: to,
                            bounds: bounds,
                            maxDrives: config.maxDrives,
                            maxPoints: config.maxPoints,
                            regionKey: cacheKey,
                            minDistanceMeters: config.minDistanceMeters
                        )
                    }
                }
            }
            if Task.isCancelled { return }
            if let delay = yieldDelayNanoseconds {
                try? await Task.sleep(nanoseconds: delay)
            } else {
                await Task.yield()
            }
            index = end
        }
    }

    private func loadHotspotAnalysis() -> HotspotAnalysis? {
        guard let data = UserDefaults.standard.data(forKey: hotspotAnalysisKey) else { return nil }
        return try? JSONDecoder().decode(HotspotAnalysis.self, from: data)
    }

    private func storeHotspotAnalysis(_ analysis: HotspotAnalysis) {
        if let data = try? JSONEncoder().encode(analysis) {
            UserDefaults.standard.set(data, forKey: hotspotAnalysisKey)
        }
    }

    private nonisolated static func buildHotspotBins(
        points: [HotspotPoint],
        latScale: Double,
        lonScale: Double
    ) -> [HotspotBinKey: HotspotBin] {
        guard !points.isEmpty else { return [:] }

        let latitudes = points.map(\.latitude)
        let longitudes = points.map(\.longitude)
        let count = points.count
        let length = vDSP_Length(count)
        var invLatScale = 1.0 / latScale
        var invLonScale = 1.0 / lonScale

        var latScaled = [Double](repeating: 0, count: count)
        var lonScaled = [Double](repeating: 0, count: count)
        vDSP_vsmulD(latitudes, 1, &invLatScale, &latScaled, 1, length)
        vDSP_vsmulD(longitudes, 1, &invLonScale, &lonScaled, 1, length)

        var n = Int32(count)
        vvfloor(&latScaled, latScaled, &n)
        vvfloor(&lonScaled, lonScaled, &n)

        var bins: [HotspotBinKey: HotspotBin] = [:]
        bins.reserveCapacity(min(256, count))

        for index in 0..<count {
            if Task.isCancelled { return [:] }
            let key = HotspotBinKey(
                latBin: Int(latScaled[index]),
                lonBin: Int(lonScaled[index])
            )
            let point = points[index]
            var bin = bins[key] ?? HotspotBin()
            bin.count += 1
            bin.sumLat += point.latitude
            bin.sumLon += point.longitude
            bin.lastSeen = max(bin.lastSeen, point.timestamp)
            if point.isStart {
                bin.startCount += 1
            }
            bins[key] = bin
        }

        return bins
    }

    // MARK: - Targeted Repairs

    func refreshCarStatus(for carId: Int) async {
        guard let status = try? await dataSource.fetchStatus(for: carId) else { return }
        let context = persistence.newBackgroundContext()
        let descriptor = FetchDescriptor<CarEntity>(predicate: #Predicate { $0.id == carId })
        guard let entity = try? context.fetch(descriptor).first else { return }
        entity.batteryLevel = status.batteryLevel
        entity.estimatedRangeKm = status.estimatedRangeKm
        entity.odometerKm = status.odometer
        entity.isCharging = status.isCharging
        entity.firmwareVersion = status.firmwareVersion
        try? context.save()
    }

    func refreshDriveSummaries(from: Date, to: Date) async throws {
        let cars = try await dataSource.fetchCars()
        guard let car = selectCar(from: cars) else { throw TeslaMateError.noCarsFound }

        let drives = try await dataSource.fetchDrives(for: car.id, from: from, to: to, minDistanceKm: nil)
        let context = persistence.newBackgroundContext()
        try await persistDrivesOnly(context: context, drives: drives)
    }

    func refreshSnapshot(from: Date, to: Date) async throws {
        if let activeSnapshotRefresh {
            pendingSnapshotRefresh = (from: from, to: to)
            try await activeSnapshotRefresh.task.value
            if let pending = pendingSnapshotRefresh {
                pendingSnapshotRefresh = nil
                try await refreshSnapshot(from: pending.from, to: pending.to)
            }
            return
        }

        let id = UUID()
        let task = Task { try await self.performSnapshotRefresh(from: from, to: to) }
        activeSnapshotRefresh = ActiveTask(id: id, task: task)
        Task { [weak self] in
            _ = await task.result
            await self?.clearActiveSnapshotRefresh(id: id)
        }
        try await task.value
    }

    private func clearActiveSnapshotRefresh(id: UUID) {
        if activeSnapshotRefresh?.id == id {
            activeSnapshotRefresh = nil
        }
    }

    private func performSnapshotRefresh(from: Date, to: Date) async throws {
        setStatus(.syncing(progress: 0.0))
        defer { setStatus(.idle) }

        let cars = try await dataSource.fetchCars()
        guard let car = selectCar(from: cars) else { throw TeslaMateError.noCarsFound }
        setStatus(.syncing(progress: 0.1))

        async let drivesTask = dataSource.fetchDrives(for: car.id, from: from, to: to, minDistanceKm: nil)
        async let chargesTask = dataSource.fetchCharges(for: car.id, from: from, to: to)
        setStatus(.syncing(progress: 0.35))

        let (drives, charges) = try await (drivesTask, chargesTask)
        setStatus(.syncing(progress: 0.6))

        let context = persistence.newBackgroundContext()
        try await persistDrivesOnly(context: context, drives: drives)
        setStatus(.syncing(progress: 0.8))
        try await persistChargesOnly(context: context, charges: charges)
        setStatus(.syncing(progress: 1.0))
    }

    private func persistDrivesOnly(context: ModelContext, drives: [Drive]) async throws {
        if drives.isEmpty { return }
        var lookup = Dictionary(uniqueKeysWithValues: try await fetchExistingDriveEntities(
            ids: drives.map(\.id),
            context: context
        ).map { ($0.id, $0) })
        try await upsertDrives(drives, into: &lookup, context: context)
    }

    private func persistChargesOnly(context: ModelContext, charges: [ChargeSession]) async throws {
        if charges.isEmpty { return }
        var lookup = Dictionary(uniqueKeysWithValues: try await fetchExistingChargeEntities(
            ids: charges.map(\.id),
            context: context
        ).map { ($0.id, $0) })
        try await upsertCharges(charges, into: &lookup, context: context)
    }

    func ensureHistory(daysBack: Int) async throws {
        if let activeEnsureHistory {
            pendingEnsureHistoryDaysBack = max(pendingEnsureHistoryDaysBack ?? 0, daysBack)
            try await activeEnsureHistory.task.value
            if let pending = pendingEnsureHistoryDaysBack, pending > 0 {
                pendingEnsureHistoryDaysBack = nil
                try await ensureHistory(daysBack: pending)
            }
            return
        }

        let id = UUID()
        let task = Task { try await self.performEnsureHistory(daysBack: daysBack) }
        activeEnsureHistory = ActiveTask(id: id, task: task)
        Task { [weak self] in
            _ = await task.result
            await self?.clearActiveEnsureHistory(id: id)
        }
        try await task.value
    }

    private func clearActiveEnsureHistory(id: UUID) {
        if activeEnsureHistory?.id == id {
            activeEnsureHistory = nil
        }
    }

    private func performEnsureHistory(daysBack: Int) async throws {
        guard daysBack > 0 else { return }
        let context = persistence.newBackgroundContext()
        let now = Date()
        let targetStart = Calendar.current.date(byAdding: .day, value: -daysBack, to: now) ?? now

        var oldestDriveDescriptor = FetchDescriptor<DriveEntity>(sortBy: [SortDescriptor(\.startDate, order: .forward)])
        oldestDriveDescriptor.fetchLimit = 1
        let oldestDrive = try context.fetch(oldestDriveDescriptor).first?.startDate

        var oldestChargeDescriptor = FetchDescriptor<ChargeSessionEntity>(sortBy: [SortDescriptor(\.startDate, order: .forward)])
        oldestChargeDescriptor.fetchLimit = 1
        let oldestCharge = try context.fetch(oldestChargeDescriptor).first?.startDate

        let oldest = [oldestDrive, oldestCharge].compactMap { $0 }.min()
        guard let oldest else {
            try await initialSync(historyMonths: max(1, Int(ceil(Double(daysBack) / 30.0))), startDate: targetStart)
            return
        }

        guard oldest > targetStart else { return }
        let missingSeconds = oldest.timeIntervalSince(targetStart)
        let missingDays = max(1, Int(ceil(missingSeconds / 86_400.0)))
        let missingMonths = max(1, Int(ceil(Double(missingDays) / 30.0)))
        try await loadMoreHistory(monthsBack: missingMonths)
    }
    
    private func persistBatteryHistory(context: ModelContext, history: [BatteryHealth]) async throws {
        let existingSnapshots = try context.fetch(FetchDescriptor<BatteryHealthSnapshotEntity>())
        var snapshotLookup = Dictionary(uniqueKeysWithValues: existingSnapshots.map { ($0.timestamp, $0) })
        let existingTimestamps = Set(existingSnapshots.map { $0.timestamp })
        
        for snapshot in history {
            let entity = snapshotLookup[snapshot.timestamp] ?? BatteryHealthSnapshotEntity(
                carId: snapshot.carId,
                timestamp: snapshot.timestamp,
                usableKWh: snapshot.usableKWh,
                nominalKWh: snapshot.nominalKWh,
                capacityRatio: snapshot.capacityRatio,
                maxRangeKm: snapshot.maxRangeKm,
                rangeLostKm: snapshot.rangeLostKm,
                odometerKm: snapshot.odometerKm
            )
            
            if existingTimestamps.contains(snapshot.timestamp) {
                // Update existing
                entity.usableKWh = snapshot.usableKWh
                entity.nominalKWh = snapshot.nominalKWh
                entity.capacityRatio = snapshot.capacityRatio
                entity.maxRangeKm = snapshot.maxRangeKm
                entity.rangeLostKm = snapshot.rangeLostKm
                entity.odometerKm = snapshot.odometerKm
            }
            
            if snapshotLookup[snapshot.timestamp] == nil {
                snapshotLookup[snapshot.timestamp] = entity
                context.insert(entity)
            }
        }
    }
    
    // MARK: - Battery Health Calculation (TeslaMate Logic)
    
    private func calculateAndStoreBatteryHealth(context: ModelContext, car: CarEntity) throws {
        // Fetch candidates for battery health calculation
        // Simplified predicate to avoid compiler timeout
        var descriptor = FetchDescriptor<ChargeSessionEntity>(
            predicate: #Predicate {
                $0.durationSeconds > 600 &&
                $0.energyAddedKWh > 0
            },
            sortBy: [SortDescriptor(\.startDate, order: .reverse)]
        )
        descriptor.fetchLimit = 80 // Fetch more to filter in memory

        let candidateCharges = try context.fetch(descriptor)
        guard !candidateCharges.isEmpty else { return }

        let carEfficiency = car.efficiencyWhPerKm ?? 160.0 // Default fallback if missing
        let nominalKWh = car.originalBatteryCapacity ?? 75.0 // Fallback

        let estimates: [(date: Date, capacity: Double, socDelta: Int)] = candidateCharges.compactMap { charge in
            guard let endSoc = charge.endSoc,
                  let startSoc = charge.startSoc,
                  endSoc >= 99 else { return nil }
            let delta = endSoc - startSoc
            guard delta > 0 else { return nil }
            let energyAdded = charge.energyAddedKWh
            guard energyAdded > 0 else { return nil }
            let fullCapacity = energyAdded / (Double(delta) / 100.0)
            guard fullCapacity > 20, fullCapacity < 200 else { return nil }
            return (charge.startDate, fullCapacity, delta)
        }

        let preferred = estimates.filter { $0.socDelta >= 20 }
        let pool = preferred.isEmpty ? estimates : preferred
        guard !pool.isEmpty else { return }

        let recentSamples = Array(pool.prefix(5))
        let sortedCapacities = recentSamples.map(\.capacity).sorted()
        let medianCapacity = sortedCapacities[sortedCapacities.count / 2]
        let usableKWh = medianCapacity

        let maxRangeKm = carEfficiency > 0 ? (usableKWh * 1000.0) / carEfficiency : 0
        let nominalRangeKm = carEfficiency > 0 ? (nominalKWh * 1000.0) / carEfficiency : 0

        // Create snapshot
        let now = Date()
        
        // Check if we already have a snapshot for today
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: now)
        let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay)!
        
        var snapshotDescriptor = FetchDescriptor<BatteryHealthSnapshotEntity>(
            predicate: #Predicate { $0.timestamp >= startOfDay && $0.timestamp < endOfDay }
        )
        snapshotDescriptor.fetchLimit = 1
        
        if let existing = try context.fetch(snapshotDescriptor).first {
            existing.usableKWh = usableKWh
            existing.capacityRatio = nominalKWh > 0 ? usableKWh / nominalKWh : 0
            existing.maxRangeKm = maxRangeKm
            existing.rangeLostKm = nominalRangeKm > 0 ? max(0, nominalRangeKm - maxRangeKm) : 0
        } else {
            let snapshot = BatteryHealthSnapshotEntity(
                carId: car.id,
                timestamp: now,
                usableKWh: usableKWh,
                nominalKWh: nominalKWh,
                capacityRatio: nominalKWh > 0 ? usableKWh / nominalKWh : 0,
                maxRangeKm: maxRangeKm,
                rangeLostKm: nominalRangeKm > 0 ? max(0, nominalRangeKm - maxRangeKm) : 0,
                odometerKm: car.odometerKm
            )
            context.insert(snapshot)
        }
    }
    
    // MARK: - Historical Metrics
    
    func fetchHistoricalBatteryMetrics() async throws {
        setStatus(.syncing(progress: 0.0))
        
        status = .syncing(progress: 0.0)

        do {
            // Get car and capacity
            let context = persistence.newBackgroundContext()
            let now = Date()
            let cars = try context.fetch(FetchDescriptor<CarEntity>())
            guard let car = selectCarEntity(from: cars) else { throw TeslaMateError.noCarsFound }

            let nominalCapacity = car.originalBatteryCapacity ?? 0.0

            let history = try await dataSource.fetchBatteryHealthHistory(for: car.id, nominalCapacity: nominalCapacity)

            try await persistBatteryHistory(context: context, history: history)

            try context.save()
            setStatus(.idle)
            UserDefaults.standard.set(now, forKey: lastSyncKey)
        } catch {
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }

    // MARK: - Global Settings

    private func refreshGlobalSettings() async {
        do {
            let settings = try await dataSource.fetchGlobalSettings()
            await MainActor.run {
                GlobalSettingsStore.save(settings)
                UnitsPreference.shared.apply(globalSettings: settings)
            }
        } catch {
            // Swallow errors and rely on local defaults when unreachable
        }
    }
}

nonisolated private struct TraceCacheKey: Hashable, Sendable {
    let carId: Int
    let spanDays: Int
    let gridMeters: Int
    let maxSegments: Int

    init(carId: Int, from: Date, to: Date, gridMeters: Double, maxSegments: Int) {
        let span = max(1, Int(round(to.timeIntervalSince(from) / 86_400.0)))
        self.carId = carId
        self.spanDays = Self.normalizedSpanDays(span)
        self.gridMeters = Int(gridMeters.rounded())
        self.maxSegments = maxSegments
    }

    var fileName: String {
        "trace-\(carId)-\(spanDays)-\(gridMeters)-\(maxSegments).json"
    }

    static func normalizedSpanDays(_ spanDays: Int) -> Int {
        switch spanDays {
        case 150...210:
            return 180
        case 330...410:
            return 365
        default:
            return spanDays
        }
    }
}

nonisolated private struct TraceCacheEntry {
    let segments: [TraceSegment]
    let from: Date
    let to: Date
    let timestamp: Date
    let referenceLat: Double?
    let sampleStride: Int?
    let storageMaxSegments: Int

    func covers(from: Date, to: Date) -> Bool {
        self.from <= from && self.to >= to
    }
}

nonisolated private struct HotspotPoint: Sendable {
    let latitude: Double
    let longitude: Double
    let timestamp: TimeInterval
    let isStart: Bool
}

nonisolated private struct HotspotDrive: Sendable {
    let startLatitude: Double?
    let startLongitude: Double?
    let endLatitude: Double?
    let endLongitude: Double?
    let startDate: Date
    let endDate: Date
    let durationMinutes: Int
}

nonisolated private struct HotspotCandidate {
    let latitude: Double
    let longitude: Double
    let count: Int
    let startRatio: Double
}

nonisolated private struct HotspotBinKey: Hashable, Sendable {
    let latBin: Int
    let lonBin: Int
}

nonisolated private struct HotspotBin: Sendable {
    var count: Int = 0
    var startCount: Int = 0
    var sumLat: Double = 0
    var sumLon: Double = 0
    var lastSeen: TimeInterval = 0
    // NEW: Enhanced temporal tracking
    var nightVisits: Int = 0  // 10 PM - 6 AM
    var weekdayMorningDepartures: Int = 0  // Mon-Fri 6-9 AM
    var weekdayEveningArrivals: Int = 0  // Mon-Fri 5-8 PM
    var weekendVisits: Int = 0  // Sat-Sun
    var totalDwellTime: TimeInterval = 0  // For calculating average
    var visitTimes: [TimeInterval] = []  // For regularity calculation
}

nonisolated private enum HotspotType: String, Codable, Sendable {
    case home        // High dwell time + night visits + weekend presence
    case work        // Weekday morning departures + evening arrivals
    case frequent    // High visit count but doesn't fit home/work pattern
    case occasional  // Low priority location
}

nonisolated private struct Hotspot: Codable, Sendable {
    let latitude: Double
    let longitude: Double
    let score: Double
    let count: Int
    let startRatio: Double
    let type: HotspotType  // NEW: Classification based on temporal patterns
    let features: [Float]?  // NEW: Store features for debugging/analysis

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    // Helper to create hotspot with type classification
    init(latitude: Double, longitude: Double, score: Double, count: Int, startRatio: Double, type: HotspotType = .occasional, features: [Float]? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.score = score
        self.count = count
        self.startRatio = startRatio
        self.type = type
        self.features = features
    }
}

nonisolated private struct HotspotCorridor: Codable, Sendable {
    let fromIndex: Int
    let toIndex: Int
    let count: Int
    let centerLat: Double
    let centerLon: Double
    let spanLat: Double
    let spanLon: Double
}

nonisolated private struct HotspotAnalysis: Codable, Sendable {
    let createdAt: TimeInterval
    let hotspots: [Hotspot]
    let corridors: [HotspotCorridor]
}

nonisolated private struct TraceCachePayload: Codable {
    let carId: Int
    let spanDays: Int
    let gridMeters: Int
    let maxSegments: Int
    let from: TimeInterval
    let to: TimeInterval
    let segments: [TraceSegment]
    let createdAt: TimeInterval
    let referenceLat: Double?
    let sampleStride: Int?
    let storageMaxSegments: Int?
}

private actor TraceCache {
    private var entries: [TraceCacheKey: TraceCacheEntry] = [:]
    private var order: [TraceCacheKey] = []
    private let maxEntries = 8
    private let ttl: TimeInterval = 600
    private let diskTTL: TimeInterval = 30 * 24 * 60 * 60
    private let maxDiskBytes: Int64 = 1_024 * 1_024 * 1_024

    func value(for key: TraceCacheKey) async -> TraceCacheEntry? {
        if let entry = entries[key] {
            if Date().timeIntervalSince(entry.timestamp) > ttl {
                removeValue(for: key)
            } else {
                touch(key)
                return entry
            }
        }

        if let entry = await loadFromDisk(for: key) {
            entries[key] = entry
            touch(key)
            pruneIfNeeded()
            return entry
        }
        return nil
    }

    func store(_ entry: TraceCacheEntry, for key: TraceCacheKey) async {
        entries[key] = entry
        touch(key)
        pruneIfNeeded()
        await storeToDisk(entry, for: key)
        await pruneDiskIfNeeded()
    }

    private func removeValue(for key: TraceCacheKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    private func touch(_ key: TraceCacheKey) {
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
    }

    private func pruneIfNeeded() {
        while order.count > maxEntries {
            if let last = order.last {
                entries[last] = nil
                order.removeLast()
            } else {
                break
            }
        }
    }

    private func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = base.appendingPathComponent("teslatlas-trace-cache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func fileURL(for key: TraceCacheKey) -> URL? {
        cacheDirectory()?.appendingPathComponent(key.fileName)
    }

    private func loadFromDisk(for key: TraceCacheKey) async -> TraceCacheEntry? {
        guard let url = fileURL(for: key) else { return nil }
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        guard let data else { return nil }
        guard let payload = try? JSONDecoder().decode(TraceCachePayload.self, from: data) else { return nil }

        let createdAt = Date(timeIntervalSince1970: payload.createdAt)
        if Date().timeIntervalSince(createdAt) > diskTTL {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        return TraceCacheEntry(
            segments: payload.segments,
            from: Date(timeIntervalSince1970: payload.from),
            to: Date(timeIntervalSince1970: payload.to),
            timestamp: createdAt,
            referenceLat: payload.referenceLat,
            sampleStride: payload.sampleStride,
            storageMaxSegments: payload.storageMaxSegments ?? payload.maxSegments
        )
    }

    private func storeToDisk(_ entry: TraceCacheEntry, for key: TraceCacheKey) async {
        guard let url = fileURL(for: key) else { return }
        let payload = TraceCachePayload(
            carId: key.carId,
            spanDays: key.spanDays,
            gridMeters: key.gridMeters,
            maxSegments: key.maxSegments,
            from: entry.from.timeIntervalSince1970,
            to: entry.to.timeIntervalSince1970,
            segments: entry.segments,
            createdAt: entry.timestamp.timeIntervalSince1970,
            referenceLat: entry.referenceLat,
            sampleStride: entry.sampleStride,
            storageMaxSegments: entry.storageMaxSegments
        )

        let data = try? JSONEncoder().encode(payload)
        guard let data else { return }
        _ = await Task.detached(priority: .utility) {
            try? data.write(to: url, options: [.atomic])
        }.value
    }

    private func pruneDiskIfNeeded() async {
        guard let directory = cacheDirectory() else { return }
        await pruneCacheDirectory(directory, maxBytes: maxDiskBytes)
    }
}

nonisolated private struct LocalRouteCacheKey: Hashable {
    let carId: Int
    let fromDay: Int
    let toDay: Int
    let maxDrives: Int
    let maxPoints: Int
    let regionKey: String

    var fileName: String {
        "localroutes-\(carId)-\(fromDay)-\(toDay)-\(maxDrives)-\(maxPoints)-\(regionKey).json"
    }
}

nonisolated private struct LocalRouteCacheEntry {
    let driveIds: [Int]
    let timestamp: Date
}

nonisolated private struct LocalRouteCachePayload: Codable {
    let carId: Int
    let fromDay: Int
    let toDay: Int
    let maxDrives: Int
    let maxPoints: Int
    let regionKey: String
    let driveIds: [Int]
    let createdAt: TimeInterval
}

nonisolated private struct LocalRouteCacheResult {
    let driveIds: [Int]
    let isStale: Bool
}

private actor LocalRouteCache {
    private var entries: [LocalRouteCacheKey: LocalRouteCacheEntry] = [:]
    private var order: [LocalRouteCacheKey] = []
    private let maxEntries = 24
    private let ttl: TimeInterval = 6 * 60 * 60
    private let refreshTTL: TimeInterval = 60 * 60
    private let diskTTL: TimeInterval = 30 * 24 * 60 * 60
    private let maxDiskBytes: Int64 = 50 * 1024 * 1024

    func value(for key: LocalRouteCacheKey) async -> LocalRouteCacheResult? {
        if let entry = entries[key] {
            let age = Date().timeIntervalSince(entry.timestamp)
            if age > ttl {
                removeValue(for: key)
            } else {
                touch(key)
                return LocalRouteCacheResult(driveIds: entry.driveIds, isStale: age > refreshTTL)
            }
        }

        if let entry = await loadFromDisk(for: key) {
            entries[key] = entry
            touch(key)
            pruneIfNeeded()
            let age = Date().timeIntervalSince(entry.timestamp)
            return LocalRouteCacheResult(driveIds: entry.driveIds, isStale: age > refreshTTL)
        }
        return nil
    }

    func store(_ entry: LocalRouteCacheEntry, for key: LocalRouteCacheKey) async {
        entries[key] = entry
        touch(key)
        pruneIfNeeded()
        await storeToDisk(entry, for: key)
        await pruneDiskIfNeeded()
    }

    private func removeValue(for key: LocalRouteCacheKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    private func touch(_ key: LocalRouteCacheKey) {
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
    }

    private func pruneIfNeeded() {
        while order.count > maxEntries {
            if let last = order.last {
                entries[last] = nil
                order.removeLast()
            } else {
                break
            }
        }
    }

    private func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = base.appendingPathComponent("teslatlas-local-route-cache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func fileURL(for key: LocalRouteCacheKey) -> URL? {
        cacheDirectory()?.appendingPathComponent(key.fileName)
    }

    private func loadFromDisk(for key: LocalRouteCacheKey) async -> LocalRouteCacheEntry? {
        guard let url = fileURL(for: key) else { return nil }
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        guard let data else { return nil }
        guard let payload = try? JSONDecoder().decode(LocalRouteCachePayload.self, from: data) else { return nil }

        let createdAt = Date(timeIntervalSince1970: payload.createdAt)
        if Date().timeIntervalSince(createdAt) > diskTTL {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        return LocalRouteCacheEntry(
            driveIds: payload.driveIds,
            timestamp: createdAt
        )
    }

    private func storeToDisk(_ entry: LocalRouteCacheEntry, for key: LocalRouteCacheKey) async {
        guard let url = fileURL(for: key) else { return }
        let payload = LocalRouteCachePayload(
            carId: key.carId,
            fromDay: key.fromDay,
            toDay: key.toDay,
            maxDrives: key.maxDrives,
            maxPoints: key.maxPoints,
            regionKey: key.regionKey,
            driveIds: entry.driveIds,
            createdAt: entry.timestamp.timeIntervalSince1970
        )
        let data = try? JSONEncoder().encode(payload)
        guard let data else { return }
        _ = await Task.detached(priority: .utility) {
            try? data.write(to: url, options: [.atomic])
        }.value
    }

    private func pruneDiskIfNeeded() async {
        guard let directory = cacheDirectory() else { return }
        await pruneCacheDirectory(directory, maxBytes: maxDiskBytes)
    }
}

nonisolated private struct LocalRouteRenderCacheKey: Hashable {
    let carId: Int
    let fromDay: Int
    let toDay: Int
    let maxDrives: Int
    let maxPoints: Int
    let minDistanceBucket: Int
    let regionKey: String

    var fileName: String {
        "localrender-\(carId)-\(fromDay)-\(toDay)-\(maxDrives)-\(maxPoints)-\(minDistanceBucket)-\(regionKey).json"
    }
}

nonisolated private struct LocalRouteRenderCacheEntry {
    let polylines: [[CLLocationCoordinate2D]]
    let timestamp: Date
}

nonisolated private struct LocalRouteRenderCachePayload: Codable {
    let carId: Int
    let fromDay: Int
    let toDay: Int
    let maxDrives: Int
    let maxPoints: Int
    let minDistanceBucket: Int
    let regionKey: String
    let polylines: [[Double]]
    let createdAt: TimeInterval
}

nonisolated private struct LocalRouteRenderCacheResult {
    let polylines: [[CLLocationCoordinate2D]]
    let isStale: Bool
}

private actor LocalRouteRenderCache {
    private var entries: [LocalRouteRenderCacheKey: LocalRouteRenderCacheEntry] = [:]
    private var order: [LocalRouteRenderCacheKey] = []
    private let maxEntries = 24
    private let ttl: TimeInterval = 24 * 60 * 60
    private let refreshTTL: TimeInterval = 6 * 60 * 60
    private let diskTTL: TimeInterval = 60 * 24 * 60 * 60
    private let maxDiskBytes: Int64 = 750 * 1024 * 1024

    func value(for key: LocalRouteRenderCacheKey) async -> LocalRouteRenderCacheResult? {
        if let entry = entries[key] {
            let age = Date().timeIntervalSince(entry.timestamp)
            if age > ttl {
                removeValue(for: key)
            } else {
                touch(key)
                return LocalRouteRenderCacheResult(polylines: entry.polylines, isStale: age > refreshTTL)
            }
        }

        if let entry = await loadFromDisk(for: key) {
            entries[key] = entry
            touch(key)
            pruneIfNeeded()
            let age = Date().timeIntervalSince(entry.timestamp)
            return LocalRouteRenderCacheResult(polylines: entry.polylines, isStale: age > refreshTTL)
        }
        return nil
    }

    func store(_ entry: LocalRouteRenderCacheEntry, for key: LocalRouteRenderCacheKey) async {
        entries[key] = entry
        touch(key)
        pruneIfNeeded()
        await storeToDisk(entry, for: key)
        await pruneDiskIfNeeded()
    }

    private func removeValue(for key: LocalRouteRenderCacheKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    private func touch(_ key: LocalRouteRenderCacheKey) {
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
    }

    private func pruneIfNeeded() {
        while order.count > maxEntries {
            if let last = order.last {
                entries[last] = nil
                order.removeLast()
            } else {
                break
            }
        }
    }

    private func encodePolylines(_ polylines: [[CLLocationCoordinate2D]]) -> [[Double]] {
        polylines.map { coords in
            var values: [Double] = []
            values.reserveCapacity(coords.count * 2)
            for coord in coords {
                values.append(coord.latitude)
                values.append(coord.longitude)
            }
            return values
        }
    }

    private func decodePolylines(_ encoded: [[Double]]) -> [[CLLocationCoordinate2D]] {
        encoded.compactMap { values in
            guard values.count >= 4 else { return nil }
            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(values.count / 2)
            var idx = 0
            while idx + 1 < values.count {
                coords.append(CLLocationCoordinate2D(latitude: values[idx], longitude: values[idx + 1]))
                idx += 2
            }
            return coords
        }
    }

    private func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = base.appendingPathComponent("teslatlas-local-route-render-cache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func fileURL(for key: LocalRouteRenderCacheKey) -> URL? {
        cacheDirectory()?.appendingPathComponent(key.fileName)
    }

    private func loadFromDisk(for key: LocalRouteRenderCacheKey) async -> LocalRouteRenderCacheEntry? {
        guard let url = fileURL(for: key) else { return nil }
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        guard let data else { return nil }
        guard let payload = try? JSONDecoder().decode(LocalRouteRenderCachePayload.self, from: data) else { return nil }

        let createdAt = Date(timeIntervalSince1970: payload.createdAt)
        if Date().timeIntervalSince(createdAt) > diskTTL {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        let polylines = decodePolylines(payload.polylines)
        guard !polylines.isEmpty else { return nil }
        return LocalRouteRenderCacheEntry(polylines: polylines, timestamp: createdAt)
    }

    private func storeToDisk(_ entry: LocalRouteRenderCacheEntry, for key: LocalRouteRenderCacheKey) async {
        guard let url = fileURL(for: key) else { return }
        let payload = LocalRouteRenderCachePayload(
            carId: key.carId,
            fromDay: key.fromDay,
            toDay: key.toDay,
            maxDrives: key.maxDrives,
            maxPoints: key.maxPoints,
            minDistanceBucket: key.minDistanceBucket,
            regionKey: key.regionKey,
            polylines: encodePolylines(entry.polylines),
            createdAt: entry.timestamp.timeIntervalSince1970
        )
        let data = try? JSONEncoder().encode(payload)
        guard let data else { return }
        _ = await Task.detached(priority: .utility) {
            try? data.write(to: url, options: [.atomic])
        }.value
    }

    private func pruneDiskIfNeeded() async {
        guard let directory = cacheDirectory() else { return }
        await pruneCacheDirectory(directory, maxBytes: maxDiskBytes)
    }
}

nonisolated private func pruneCacheDirectory(_ directory: URL, maxBytes: Int64) async {
    _ = await Task.detached(priority: .utility) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int64)] = []
        var total: Int64 = 0
        entries.reserveCapacity(urls.count)

        for url in urls {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.totalFileAllocatedSize
                             ?? values?.fileAllocatedSize
                             ?? values?.fileSize
                             ?? 0)
            let date = values?.contentModificationDate ?? Date.distantPast
            total += size
            entries.append((url: url, date: date, size: size))
        }

        guard total > maxBytes else { return }
        let sorted = entries.sorted { $0.date < $1.date }
        var running = total
        for entry in sorted {
            try? fileManager.removeItem(at: entry.url)
            running -= entry.size
            if running <= maxBytes { break }
        }
    }.value
}
