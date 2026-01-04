//
//  TeslaMateDBClient.swift
//  Teslatlas
//
//  Direct PostgreSQL database client for TeslaMate

import Foundation
import PostgresNIO
import CoreLocation
import MapKit

final class TeslaMateDBClient: TeslaMateDataSource {
    private let configuration: DBConfiguration
    private let pool: TeslaMatePostgresPool
    
    struct DBConfiguration: Codable {
        let host: String
        let port: Int
        let user: String
        let password: String
        let databaseName: String
    }
    
    init(configuration: DBConfiguration, pool: TeslaMatePostgresPool? = nil) {
        self.configuration = configuration
        self.pool = pool ?? TeslaMatePostgresPool(configuration: configuration)
    }
    
    // MARK: - Connection Test
    
    func validateConnection() async throws -> Bool {
        try await withConnection { _ in true }
    }
    
    // MARK: - TeslaMateDataSource
    
    func fetchGlobalSettings() async throws -> GlobalSettings {
        return try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT unit_of_length,
                       unit_of_temperature,
                       preferred_range,
                       language,
                       unit_of_pressure
                FROM settings
                LIMIT 1
                """
            ).get()
            
            if let row = result.rows.first {
                let access = row.makeRandomAccess()
                return GlobalSettings(
                    unitOfLength: access.string("unit_of_length") ?? "km",
                    unitOfTemperature: access.string("unit_of_temperature") ?? "C",
                    currency: "USD",
                    timezone: TimeZone.current.identifier
                )
            }
            
            return GlobalSettings(
                unitOfLength: "km",
                unitOfTemperature: "C",
                currency: "USD",
                timezone: TimeZone.current.identifier
            )
        }
    }
    
    func fetchCars() async throws -> [Car] {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT id,
                       COALESCE(name, 'Car ' || id) AS name,
                       COALESCE(marketing_name, trim_badging, model) AS model,
                       vin,
                       efficiency
                FROM cars
                ORDER BY id ASC
                """
            ).get()
            
            return result.rows.map { row in
                let access = row.makeRandomAccess()
                let rawEfficiency = access.double("efficiency")
                let normalizedEfficiency: Double?
                if let eff = rawEfficiency {
                    normalizedEfficiency = eff < 1.0 ? eff * 1000.0 : eff
                } else {
                    normalizedEfficiency = nil
                }
                return Car(
                    id: access.int("id") ?? 0,
                    name: access.string("name") ?? "Car",
                    model: access.string("model") ?? "Tesla",
                    vin: access.string("vin"),
                    firmwareVersion: nil,
                    efficiencyWhPerKm: normalizedEfficiency
                )
            }
        }
    }
    
    func fetchStatus(for carId: Int) async throws -> CarStatus {
        try await withConnection { conn in
            // Fetch status
            let result = try await conn.query(
                """
                SELECT p.date,
                       p.odometer,
                       p.ideal_battery_range_km,
                       p.battery_level,
                       p.usable_battery_level,
                       p.outside_temp,
                       p.inside_temp,
                       p.is_climate_on,
                       p.power,
                       p.speed
                FROM positions p
                WHERE p.car_id = $1
                ORDER BY p.date DESC
                LIMIT 1
                """,
                [PostgresData(int: carId)]
            ).get()
            
            guard let row = result.rows.first else { throw TeslaMateError.missingData }
            let access = row.makeRandomAccess()
            
            let positionDate = access.date("date") ?? Date()
            let now = Date()
            let speed = access.int("speed") ?? 0
            let isDriving = speed > 0
            var latestChargerPower: Double?
            var latestChargeDate: Date?
            var latestChargingState: String?
            var latestActiveChargeStart: Date?

            if let chargeResult = try? await conn.query(
                """
                SELECT ch.date, ch.charger_power, ch.charging_state
                FROM charges ch
                JOIN charging_processes cp ON cp.id = ch.charging_process_id
                WHERE cp.car_id = $1
                ORDER BY ch.date DESC
                LIMIT 1
                """,
                [PostgresData(int: carId)]
            ).get(), let chargeRow = chargeResult.rows.first {
                let chargeAccess = chargeRow.makeRandomAccess()
                latestChargeDate = chargeAccess.date("date")
                latestChargerPower = chargeAccess.double("charger_power")
                latestChargingState = chargeAccess.string("charging_state")?.lowercased()
            }

            if let activeResult = try? await conn.query(
                """
                SELECT start_date
                FROM charging_processes
                WHERE car_id = $1 AND end_date IS NULL
                ORDER BY start_date DESC
                LIMIT 1
                """,
                [PostgresData(int: carId)]
            ).get(), let activeRow = activeResult.rows.first {
                latestActiveChargeStart = activeRow.makeRandomAccess().date("start_date")
            }

            let isChargingFromCharge: Bool = {
                guard let chargerPower = latestChargerPower, chargerPower > 0 else { return false }
                guard let chargeDate = latestChargeDate else { return true }
                return abs(chargeDate.timeIntervalSince(now)) < (60 * 30)
            }()

            let isChargingFromState: Bool = {
                guard let state = latestChargingState else { return false }
                let isActiveState = state == "charging" || state == "starting"
                guard isActiveState else { return false }
                guard let chargeDate = latestChargeDate else { return true }
                return abs(chargeDate.timeIntervalSince(now)) < (60 * 60)
            }()

            let isActiveChargeRecent: Bool = {
                guard let startDate = latestActiveChargeStart else { return false }
                let windowStart = now.addingTimeInterval(-60 * 60 * 24)
                return startDate >= windowStart && startDate <= now
            }()

            let isCharging = isChargingFromCharge || isChargingFromState || isActiveChargeRecent
            
            // Fetch firmware version separately
            var firmwareVersion: String? = nil
            if let updateResult = try? await conn.query(
                "SELECT version FROM updates WHERE car_id = $1 ORDER BY start_date DESC LIMIT 1",
                [PostgresData(int: carId)]
            ).get(), let updateRow = updateResult.rows.first {
                firmwareVersion = updateRow.makeRandomAccess().string("version")
            }
            
            return CarStatus(
                carId: carId,
                timestamp: positionDate,
                state: isDriving ? .driving : (isCharging ? .charging : .parked),
                batteryLevel: access.int("battery_level") ?? 0,
                usableBatteryLevel: access.int("usable_battery_level"),
                estimatedRangeKm: access.double("ideal_battery_range_km") ?? 0,
                idealRangeKm: access.double("ideal_battery_range_km"),
                odometer: access.double("odometer") ?? 0,
                insideTempC: access.double("inside_temp"),
                outsideTempC: access.double("outside_temp"),
                firmwareVersion: firmwareVersion,
                isClimateOn: access.bool("is_climate_on") ?? false,
                isCharging: isCharging,
                chargeEnergyAdded: nil,
                chargeLimitSoc: nil
            )
        }
    }
    
    func fetchBatteryHealth(for carId: Int, nominalCapacity: Double) async throws -> BatteryHealth {
        let nominal = nominalCapacity > 0 ? nominalCapacity : 78.0
        guard let latest = try await fetchBatteryHealthHistory(for: carId, nominalCapacity: nominal).first else {
            throw TeslaMateError.missingData
        }
        return latest
    }
    
    func fetchBatteryHealthHistory(for carId: Int, nominalCapacity: Double) async throws -> [BatteryHealth] {
        let nominal = nominalCapacity > 0 ? nominalCapacity : 78.0
        let efficiencyWhPerKm = try await carEfficiencyWhPerKm(for: carId) ?? 150.0
        return try await withConnection { conn in
            func loadChargeSnapshots(fullChargesOnly: Bool) async throws -> [BatteryHealth] {
                let fullChargeFilter = fullChargesOnly ? "WHERE agg.end_soc >= 99" : ""
                let result = try await conn.query(
                    """
                    WITH agg AS (
                        SELECT cp.id AS charging_process_id,
                               COALESCE(MAX(ch.charge_energy_added), cp.charge_energy_added, 0) AS energy_added_kwh,
                               COALESCE(MAX(ch.ideal_battery_range_km), cp.end_ideal_range_km, 0) AS end_range_km,
                               COALESCE(cp.start_battery_level, MIN(ch.battery_level)) AS start_soc,
                               COALESCE(MAX(ch.battery_level), cp.end_battery_level, 0) AS end_soc,
                               MAX(ch.date) FILTER (WHERE ch.date IS NOT NULL) AS end_date,
                               cp.end_date AS cp_end_date
                        FROM charging_processes cp
                        LEFT JOIN charges ch ON ch.charging_process_id = cp.id
                        WHERE cp.car_id = $1
                        GROUP BY cp.id, cp.end_date, cp.start_battery_level
                    )
                    SELECT COALESCE(agg.end_date, agg.cp_end_date) AS timestamp,
                           agg.energy_added_kwh AS usable_kwh,
                           agg.end_range_km     AS end_range_km,
                           agg.start_soc        AS start_soc,
                           agg.end_soc          AS end_soc
                    FROM agg
                    \(fullChargeFilter)
                    ORDER BY timestamp DESC NULLS LAST
                    LIMIT 50
                    """,
                    [PostgresData(int: carId)]
                ).get()
                
                struct SnapshotSeed {
                    let timestamp: Date
                    let usableKWh: Double
                    let capacityRatio: Double
                    let maxRangeKm: Double
                    let rangeLostKm: Double
                }

                var seeds: [SnapshotSeed] = []
                for row in result.rows {
                    let access = row.makeRandomAccess()
                    let timestamp = access.date("timestamp") ?? Date()
                    let endRangeKm = access.double("end_range_km") ?? 0
                    let startSoc = access.double("start_soc")
                    let endSoc = access.double("end_soc") ?? 0
                    let energyAdded = access.double("usable_kwh") ?? 0

                    guard endSoc > 0 else { continue }

                    let nominalRangeKm = nominal > 0 ? (nominal * 1000.0) / efficiencyWhPerKm : 0
                    let socDelta = startSoc.map { endSoc - $0 }
                    let energyDerived: Double? = {
                        guard energyAdded > 0, let socDelta, socDelta >= 10 else { return nil }
                        let fullCapacity = energyAdded / (socDelta / 100.0)
                        guard fullCapacity > 20, fullCapacity < 200 else { return nil }
                        return fullCapacity
                    }()
                    let rangeDerived: Double? = {
                        guard endRangeKm > 0 else { return nil }
                        let derivedRange = endRangeKm / (endSoc / 100.0)
                        guard derivedRange > 0 else { return nil }
                        return (derivedRange * efficiencyWhPerKm) / 1000.0
                    }()

                    let usableCandidates = [energyDerived, rangeDerived]
                        .compactMap { $0 }
                        .filter { $0 > 0 }
                    guard let usable = usableCandidates.max() else { continue }

                    let maxRangeKm = efficiencyWhPerKm > 0 ? (usable * 1000.0) / efficiencyWhPerKm : 0
                    let capacityRatio = nominal > 0 ? min(1.1, usable / nominal) : 0
                    let rangeLostKm = nominalRangeKm > 0 ? max(0, nominalRangeKm - maxRangeKm) : 0

                    seeds.append(
                        SnapshotSeed(
                            timestamp: timestamp,
                            usableKWh: usable,
                            capacityRatio: capacityRatio,
                            maxRangeKm: maxRangeKm,
                            rangeLostKm: rangeLostKm
                        )
                    )
                }

                guard !seeds.isEmpty else { return [] }

                // Query odometer per seed to avoid scanning large position ranges.
                var odometerByIndex: [Int: Double] = [:]
                for (index, seed) in seeds.enumerated() {
                    let result = try await conn.query(
                        """
                        SELECT odometer
                        FROM positions
                        WHERE car_id = $1
                          AND date <= $2
                        ORDER BY date DESC
                        LIMIT 1
                        """,
                        [
                            PostgresData(int: carId),
                            PostgresData(date: seed.timestamp)
                        ]
                    ).get()
                    let odometer = result.rows.first?.makeRandomAccess().double("odometer") ?? 0
                    odometerByIndex[index] = odometer
                }

                return seeds.enumerated().map { index, seed in
                    BatteryHealth(
                        carId: carId,
                        timestamp: seed.timestamp,
                        usableKWh: seed.usableKWh,
                        nominalKWh: nominal,
                        capacityRatio: seed.capacityRatio,
                        maxRangeKm: seed.maxRangeKm,
                        rangeLostKm: seed.rangeLostKm,
                        odometerKm: odometerByIndex[index] ?? 0
                    )
                }
            }

            var snapshots = try await loadChargeSnapshots(fullChargesOnly: true)
            
            // Fallback: if no charge-derived snapshots, use latest position
            if snapshots.isEmpty, let position = try? await self.latestPosition(for: carId), position.batteryLevel >= 99 {
                let soc = position.batteryLevel
                let idealRange = position.idealRangeKm
                let odometer = position.odometer
                let nominalRangeKm = nominal > 0 ? (nominal * 1000.0) / efficiencyWhPerKm : idealRange
                let fullRangeKm: Double
                if soc > 0 {
                    fullRangeKm = idealRange / (soc / 100.0)
                } else {
                    fullRangeKm = idealRange
                }
                let usableFull = fullRangeKm * efficiencyWhPerKm / 1000.0
                let capacityRatio = nominalRangeKm > 0 ? min(1.1, fullRangeKm / nominalRangeKm) : (nominal > 0 ? usableFull / nominal : 0)
                let rangeLostKm = max(0, nominalRangeKm - fullRangeKm)
                
                snapshots.append(
                    BatteryHealth(
                        carId: carId,
                        timestamp: Date(),
                        usableKWh: usableFull,
                        nominalKWh: nominal > 0 ? nominal : usableFull,
                        capacityRatio: capacityRatio,
                        maxRangeKm: fullRangeKm,
                        rangeLostKm: rangeLostKm,
                        odometerKm: odometer
                    )
                )
            }
            return snapshots
        }
    }
    
    func fetchDrives(for carId: Int, from: Date, to: Date, minDistanceKm: Double?) async throws -> [Drive] {
        let efficiencyWhPerKm = try await carEfficiencyWhPerKm(for: carId) ?? 150.0
        
        func mapDrives(from result: PostgresQueryResult) -> [Drive] {
            result.rows.compactMap { row -> Drive? in
                let access = row.makeRandomAccess()
                let distance = access.double("distance") ?? 0
                if let minDist = minDistanceKm, distance < minDist { return nil }
                
                let startDate = access.date("start_date") ?? Date()
                let rawDuration = access.double("duration_min")
                let endDateFromDB = access.date("end_date")
                let durationSeconds: Double = {
                    if let endDateFromDB {
                        let delta = endDateFromDB.timeIntervalSince(startDate)
                        if delta > 0 { return delta }
                    }
                    guard let rawDuration, rawDuration > 0 else { return 0 }
                    // TeslaMate schema drift: some instances appear to store seconds in `duration_min`.
                    // Heuristic: values over 24h (in minutes) are treated as already-seconds.
                    if rawDuration > 1_440 { return rawDuration }
                    return rawDuration * 60.0
                }()
                let endDate = endDateFromDB ?? startDate.addingTimeInterval(durationSeconds)
                
                let startIdealRangeKm = access.double("start_ideal_range_km")
                let endIdealRangeKm = access.double("end_ideal_range_km")
                let energyUsedFromRangeKWh: Double? = {
                    guard let startIdealRangeKm, let endIdealRangeKm else { return nil }
                    let delta = startIdealRangeKm - endIdealRangeKm
                    guard delta > 0 else { return nil }
                    return (delta * efficiencyWhPerKm) / 1000.0
                }()

                let energyUsedKWh: Double? = energyUsedFromRangeKWh ?? (distance > 0 ? (distance * efficiencyWhPerKm) / 1000.0 : nil)
                let efficiencyWhPerKmVal = distance > 0 && energyUsedKWh != nil ? (energyUsedKWh! * 1000) / distance : nil
                let avgSpeed = durationSeconds > 0 ? (distance / (durationSeconds / 3600.0)) : nil
                
                return Drive(
                    id: access.int("id") ?? 0,
                    carId: carId,
                    startDate: startDate,
                    endDate: endDate,
                    distanceKm: distance,
                    durationSeconds: durationSeconds,
                    avgSpeedKph: avgSpeed,
                    maxSpeedKph: access.double("speed_max"),
                    energyUsedKWh: energyUsedKWh,
                    efficiencyWhPerKm: efficiencyWhPerKmVal,
                    startAddress: access.string("start_address"),
                    endAddress: access.string("end_address"),
                    startGeofence: access.string("start_geofence"),
                    endGeofence: access.string("end_geofence"),
                    startLatitude: access.double("start_lat"),
                    startLongitude: access.double("start_lng"),
                    endLatitude: access.double("end_lat"),
                    endLongitude: access.double("end_lng"),
                    encodedPolyline: nil,
                    outsideTempAvgC: access.double("outside_temp_avg"),
                    startSoc: nil,
                    endSoc: nil,
                    startRatedRangeKm: startIdealRangeKm,
                    endRatedRangeKm: endIdealRangeKm
                )
            }
        }
        
        return try await withConnection { conn in
            let parameters: [PostgresData] = [
                PostgresData(int: carId),
                PostgresData(date: from),
                PostgresData(date: to)
            ]
            
            do {
                let enhanced = try await conn.query(
                    """
                    SELECT d.id,
                           d.start_date,
                           d.end_date,
                           d.distance,
                           d.duration_min::float8 as duration_min,
                           d.speed_max,
                           d.power_max,
                           d.start_ideal_range_km,
                           d.end_ideal_range_km,
                           d.start_geofence_id,
                           d.end_geofence_id,
                           d.outside_temp_avg,
                           sg.name AS start_geofence,
                           eg.name AS end_geofence,
                           sa.display_name AS start_address,
                           ea.display_name AS end_address,
                           sp.latitude AS start_lat,
                           sp.longitude AS start_lng,
                           ep.latitude AS end_lat,
                           ep.longitude AS end_lng
                    FROM drives d
                    LEFT JOIN geofences sg ON sg.id = d.start_geofence_id
                    LEFT JOIN geofences eg ON eg.id = d.end_geofence_id
                    LEFT JOIN addresses sa ON sa.id = d.start_address_id
                    LEFT JOIN addresses ea ON ea.id = d.end_address_id
                    LEFT JOIN positions sp ON sp.id = d.start_position_id
                    LEFT JOIN positions ep ON ep.id = d.end_position_id
                    WHERE d.car_id = $1 AND d.start_date >= $2 AND d.start_date <= $3
                      AND d.distance IS NOT NULL
                    ORDER BY d.start_date DESC
                    """,
                    parameters
                ).get()
                return mapDrives(from: enhanced)
            } catch {
                let legacy = try await conn.query(
                    """
                    SELECT d.id,
                           d.start_date,
                           d.end_date,
                           d.distance,
                           d.duration_min::float8 as duration_min,
                           d.speed_max,
                           d.power_max,
                           d.start_ideal_range_km,
                           d.end_ideal_range_km,
                           d.start_geofence_id,
                           d.end_geofence_id,
                           d.outside_temp_avg,
                           sg.name AS start_geofence,
                           eg.name AS end_geofence
                    FROM drives d
                    LEFT JOIN geofences sg ON sg.id = d.start_geofence_id
                    LEFT JOIN geofences eg ON eg.id = d.end_geofence_id
                    WHERE d.car_id = $1 AND d.start_date >= $2 AND d.start_date <= $3
                      AND d.distance IS NOT NULL
                    ORDER BY d.start_date DESC
                    """,
                    parameters
                ).get()
                return mapDrives(from: legacy)
            }
        }
    }

    // MARK: - Drive Routes (DB-only)

    func fetchDriveIdsInBounds(
        carId: Int,
        from: Date,
        to: Date,
        bounds: GeoBounds,
        limit: Int
    ) async throws -> [Int] {
        let clamped = bounds.clamped()
        let cappedLimit = max(10, min(limit, 500))
        let balancedLimit = cappedLimit >= 80 ? cappedLimit : 0
        return try await withConnection { conn in
            func fetch(order: String, limit: Int) async throws -> [Int] {
                let result = try await conn.query(
                    """
                    SELECT drive_id,
                           MAX(date) AS last_date
                    FROM positions
                    WHERE car_id = $1
                      AND date >= $2 AND date <= $3
                      AND drive_id IS NOT NULL
                      AND latitude BETWEEN $4 AND $5
                      AND longitude BETWEEN $6 AND $7
                    GROUP BY drive_id
                    ORDER BY last_date \(order)
                    LIMIT $8
                    """,
                    [
                        PostgresData(int: carId),
                        PostgresData(date: from),
                        PostgresData(date: to),
                        PostgresData(double: clamped.minLatitude),
                        PostgresData(double: clamped.maxLatitude),
                        PostgresData(double: clamped.minLongitude),
                        PostgresData(double: clamped.maxLongitude),
                        PostgresData(int: limit)
                    ]
                ).get()

                var ids: [Int] = []
                ids.reserveCapacity(result.rows.count)
                for row in result.rows {
                    let access = row.makeRandomAccess()
                    if let id = access.int("drive_id") {
                        ids.append(id)
                    }
                }
                return ids
            }

            if balancedLimit > 0 {
                let recentLimit = balancedLimit / 2
                let olderLimit = balancedLimit - recentLimit
                let recent = try await fetch(order: "DESC", limit: recentLimit)
                let older = try await fetch(order: "ASC", limit: olderLimit)
                var seen = Set<Int>()
                var combined: [Int] = []
                combined.reserveCapacity(recent.count + older.count)
                for id in recent where seen.insert(id).inserted {
                    combined.append(id)
                }
                for id in older where seen.insert(id).inserted {
                    combined.append(id)
                }
                return combined
            }

            return try await fetch(order: "DESC", limit: cappedLimit)
        }
    }

    func fetchDriveRouteCoordinates(driveId: Int, maxPoints: Int = 800) async throws -> [CLLocationCoordinate2D] {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT latitude, longitude
                FROM positions
                WHERE drive_id = $1 AND latitude IS NOT NULL AND longitude IS NOT NULL
                ORDER BY date ASC
                """,
                [PostgresData(int: driveId)]
            ).get()

            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(result.rows.count)
            for row in result.rows {
                let access = row.makeRandomAccess()
                guard let lat = access.double("latitude"), let lng = access.double("longitude") else { continue }
                coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
            }

            return Self.simplifyCoordinates(coords, maxPoints: maxPoints)
        }
    }

    /// Batch fetch polyline coordinates for multiple drives in a single query
    /// This is 50-100x faster than calling fetchDriveRouteCoordinates() in a loop
    func fetchBatchDriveRouteCoordinates(driveIds: [Int], maxPoints: Int = 800) async throws -> [Int: [CLLocationCoordinate2D]] {
        guard !driveIds.isEmpty else { return [:] }

        return try await withConnection { conn in
            // Use PostgreSQL array parameter for efficient IN clause
            var bindings = PostgresBindings(capacity: 1)
            bindings.append(driveIds)
            let query = PostgresQuery(
                unsafeSQL: """
                SELECT drive_id, latitude, longitude, date
                FROM positions
                WHERE drive_id = ANY($1)
                  AND latitude IS NOT NULL
                  AND longitude IS NOT NULL
                ORDER BY drive_id ASC, date ASC
                """,
                binds: bindings
            )

            let result = try await conn.query(query, logger: conn.logger).get()

            // Group coordinates by drive_id
            var driveCoords: [Int: [CLLocationCoordinate2D]] = [:]
            var currentDriveId: Int?
            var currentCoords: [CLLocationCoordinate2D] = []

            for row in result.rows {
                let access = row.makeRandomAccess()
                guard let driveId = access.int("drive_id"),
                      let lat = access.double("latitude"),
                      let lng = access.double("longitude") else { continue }

                if let current = currentDriveId, current != driveId {
                    // New drive started, save previous one
                    driveCoords[current] = Self.simplifyCoordinates(currentCoords, maxPoints: maxPoints)
                    currentCoords = []
                }

                currentDriveId = driveId
                currentCoords.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
            }

            // Save the last drive
            if let driveId = currentDriveId {
                driveCoords[driveId] = Self.simplifyCoordinates(currentCoords, maxPoints: maxPoints)
            }

            return driveCoords
        }
    }

    func fetchDriveRouteSamples(driveId: Int, maxPoints: Int = 500) async throws -> [(coordinate: CLLocationCoordinate2D, speed: Double)] {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT latitude, longitude, speed
                FROM positions
                WHERE drive_id = $1 AND latitude IS NOT NULL AND longitude IS NOT NULL
                ORDER BY date ASC
                """,
                [PostgresData(int: driveId)]
            ).get()

            var samples: [(coordinate: CLLocationCoordinate2D, speed: Double)] = []
            samples.reserveCapacity(result.rows.count)
            for row in result.rows {
                let access = row.makeRandomAccess()
                guard let lat = access.double("latitude"), let lng = access.double("longitude") else { continue }
                let speed = access.double("speed") ?? 0
                samples.append((coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), speed: speed))
            }

            return Self.simplifySamples(samples, maxPoints: maxPoints)
        }
    }

    func fetchDrivingPositionSamples(carId: Int, from: Date, to: Date, maxPoints: Int = 3000) async throws -> [CLLocationCoordinate2D] {
        try await withConnection { conn in
            let baseParams: [PostgresData] = [
                PostgresData(int: carId),
                PostgresData(date: from),
                PostgresData(date: to)
            ]

            let countResult = try await conn.query(
                """
                SELECT COUNT(*)::int AS count
                FROM positions
                WHERE car_id = $1
                  AND date >= $2 AND date <= $3
                  AND drive_id IS NOT NULL
                  AND latitude IS NOT NULL AND longitude IS NOT NULL
                """,
                baseParams
            ).get()
            let count = countResult.rows.first?.makeRandomAccess().int("count") ?? 0
            if count <= 0 { return [] }

            let target = max(200, min(maxPoints, 20000))
            let strideBy = max(1, Int(ceil(Double(count) / Double(target))))

            let result = try await conn.query(
                """
                WITH ranked AS (
                    SELECT latitude,
                           longitude,
                           ROW_NUMBER() OVER (ORDER BY date ASC) AS rn
                    FROM positions
                    WHERE car_id = $1
                      AND date >= $2 AND date <= $3
                      AND drive_id IS NOT NULL
                      AND latitude IS NOT NULL AND longitude IS NOT NULL
                )
                SELECT latitude, longitude
                FROM ranked
                WHERE (rn % $4) = 1
                ORDER BY rn ASC
                """,
                baseParams + [PostgresData(int: strideBy)]
            ).get()

            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(result.rows.count)
            for row in result.rows {
                let access = row.makeRandomAccess()
                guard let lat = access.double("latitude"), let lng = access.double("longitude") else { continue }
                coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
            }

            return coords
        }
    }

    func fetchDrivingTraceAggregatedSegments(
        carId: Int,
        from: Date,
        to: Date,
        gridMeters: Double,
        maxSegments: Int,
        targetSamples: Int,
        topSegments: Int,
        referenceLatitude: Double? = nil,
        sampleStrideOverride: Int? = nil
    ) async throws -> (segments: [TraceSegment], referenceLatitude: Double, sampleStride: Int) {
        let grid = max(50.0, gridMeters)
        let limit = max(200, maxSegments)
        let samples = max(2_000, targetSamples)
        let topLimit = max(100, min(topSegments, limit))
        let referenceData = referenceLatitude.map { PostgresData(double: $0) } ?? .null
        let strideData = sampleStrideOverride.map { PostgresData(int: $0) } ?? .null

        return try await withConnection { conn in
            let result = try await conn.query(
                """
                WITH stats AS (
                    SELECT COUNT(*)::double precision AS total,
                           AVG(latitude) AS avg_lat
                    FROM positions
                    WHERE car_id = $1
                      AND date >= $2 AND date <= $3
                      AND drive_id IS NOT NULL
                      AND latitude IS NOT NULL AND longitude IS NOT NULL
                ),
                params AS (
                    SELECT
                        $4::double precision AS grid_m,
                        111320.0::double precision AS meters_per_deg,
                        COALESCE($8::double precision, stats.avg_lat, 0) AS ref_lat,
                        GREATEST(0.05, COS(RADIANS(COALESCE($8::double precision, stats.avg_lat, 0)))) AS cos_lat,
                        COALESCE($9::int, GREATEST(1, CEIL(stats.total / $5::double precision))::int) AS stride
                    FROM stats
                ),
                base AS (
                    SELECT id,
                           latitude,
                           longitude,
                           date,
                           drive_id
                    FROM positions
                    WHERE car_id = $1
                      AND date >= $2 AND date <= $3
                      AND drive_id IS NOT NULL
                      AND latitude IS NOT NULL AND longitude IS NOT NULL
                ),
                drive_ids AS (
                    SELECT DISTINCT drive_id
                    FROM base
                ),
                drive_bounds AS (
                    SELECT p.drive_id,
                           MIN(p.id) AS min_id,
                           MAX(p.id) AS max_id
                    FROM positions p
                    JOIN drive_ids d ON d.drive_id = p.drive_id
                    GROUP BY p.drive_id
                ),
                sampled AS (
                    SELECT b.latitude, b.longitude, b.date, b.drive_id
                    FROM base b
                    JOIN drive_bounds d ON d.drive_id = b.drive_id
                    CROSS JOIN params
                    WHERE MOD(b.id - d.min_id, params.stride) = 0
                       OR b.id = d.max_id
                ),
                ranked AS (
                    SELECT latitude,
                           longitude,
                           LAG(latitude) OVER (PARTITION BY drive_id ORDER BY date ASC) AS prev_lat,
                           LAG(longitude) OVER (PARTITION BY drive_id ORDER BY date ASC) AS prev_lon
                    FROM sampled
                ),
                snapped AS (
                    SELECT
                        FLOOR(latitude / (grid_m / meters_per_deg))::bigint AS lat_bin,
                        FLOOR(longitude / (grid_m / (meters_per_deg * cos_lat)))::bigint AS lon_bin,
                        FLOOR(prev_lat / (grid_m / meters_per_deg))::bigint AS prev_lat_bin,
                        FLOOR(prev_lon / (grid_m / (meters_per_deg * cos_lat)))::bigint AS prev_lon_bin
                    FROM ranked, params
                    WHERE prev_lat IS NOT NULL AND prev_lon IS NOT NULL
                ),
                segments AS (
                    SELECT
                        lat_bin,
                        lon_bin,
                        prev_lat_bin,
                        prev_lon_bin,
                        COUNT(*)::int AS count
                    FROM snapped
                    WHERE NOT (lat_bin = prev_lat_bin AND lon_bin = prev_lon_bin)
                    GROUP BY lat_bin, lon_bin, prev_lat_bin, prev_lon_bin
                ),
                ranked_segments AS (
                    SELECT *,
                           ROW_NUMBER() OVER (ORDER BY count DESC) AS rank_desc,
                           COUNT(*) OVER () AS total_segments
                    FROM segments
                ),
                limits AS (
                    SELECT
                        $6::int AS top_limit,
                        $7::int AS limit,
                        GREATEST(1, $7 - $6) AS sample_limit,
                        GREATEST(0, total_segments - $6) AS sample_range
                    FROM ranked_segments
                    LIMIT 1
                ),
                bucketed AS (
                    SELECT
                        rs.lat_bin,
                        rs.lon_bin,
                        rs.prev_lat_bin,
                        rs.prev_lon_bin,
                        rs.count,
                        (
                            (rs.rank_desc - limits.top_limit - 1)
                            * limits.sample_limit
                            / GREATEST(1, limits.sample_range)
                        )::int AS bucket
                    FROM ranked_segments rs, limits
                    WHERE rs.rank_desc > limits.top_limit
                ),
                sampled_buckets AS (
                    SELECT DISTINCT ON (bucket)
                        lat_bin,
                        lon_bin,
                        prev_lat_bin,
                        prev_lon_bin,
                        count
                    FROM bucketed
                    ORDER BY bucket, count DESC
                ),
                selected AS (
                    SELECT
                        rs.lat_bin,
                        rs.lon_bin,
                        rs.prev_lat_bin,
                        rs.prev_lon_bin,
                        rs.count
                    FROM ranked_segments rs, limits
                    WHERE rs.rank_desc <= limits.top_limit
                    UNION ALL
                    SELECT
                        lat_bin,
                        lon_bin,
                        prev_lat_bin,
                        prev_lon_bin,
                        count
                    FROM sampled_buckets
                )
                SELECT
                    (lat_bin + 0.5) * (grid_m / meters_per_deg) AS lat,
                    (lon_bin + 0.5) * (grid_m / (meters_per_deg * cos_lat)) AS lon,
                    (prev_lat_bin + 0.5) * (grid_m / meters_per_deg) AS prev_lat,
                    (prev_lon_bin + 0.5) * (grid_m / (meters_per_deg * cos_lat)) AS prev_lon,
                    count,
                    ref_lat,
                    stride
                FROM selected, params
                ORDER BY count DESC
                LIMIT $7
                """,
                [
                    PostgresData(int: carId),
                    PostgresData(date: from),
                    PostgresData(date: to),
                    PostgresData(double: grid),
                    PostgresData(int: samples),
                    PostgresData(int: topLimit),
                    PostgresData(int: limit),
                    referenceData,
                    strideData
                ]
            ).get()

            var segments: [TraceSegment] = []
            segments.reserveCapacity(result.rows.count)
            var resolvedRefLat = referenceLatitude ?? 0.0
            var resolvedStride = sampleStrideOverride ?? 1
            for row in result.rows {
                let access = row.makeRandomAccess()
                if let refLat = access.double("ref_lat") {
                    resolvedRefLat = refLat
                }
                if let stride = access.int("stride") {
                    resolvedStride = stride
                }
                guard let lat = access.double("lat"),
                      let lon = access.double("lon"),
                      let prevLat = access.double("prev_lat"),
                      let prevLon = access.double("prev_lon") else { continue }
                let count = access.int("count") ?? 1
                segments.append(
                    TraceSegment(
                        startLatitude: prevLat,
                        startLongitude: prevLon,
                        endLatitude: lat,
                        endLongitude: lon,
                        count: count
                    )
                )
            }

            return (segments, resolvedRefLat, resolvedStride)
        }
    }

    private static func simplifyCoordinates(
        _ coords: [CLLocationCoordinate2D],
        maxPoints: Int
    ) -> [CLLocationCoordinate2D] {
        guard coords.count > maxPoints, maxPoints > 2 else { return coords }
        let mapPoints = coords.map(MKMapPoint.init)
        guard let indices = simplifyIndices(points: mapPoints, maxPoints: maxPoints) else {
            return strideSample(coords, maxPoints: maxPoints)
        }
        return indices.map { coords[$0] }
    }

    private static func simplifySamples(
        _ samples: [(coordinate: CLLocationCoordinate2D, speed: Double)],
        maxPoints: Int
    ) -> [(coordinate: CLLocationCoordinate2D, speed: Double)] {
        guard samples.count > maxPoints, maxPoints > 2 else { return samples }
        let mapPoints = samples.map { MKMapPoint($0.coordinate) }
        guard let indices = simplifyIndices(points: mapPoints, maxPoints: maxPoints) else {
            return strideSample(samples, maxPoints: maxPoints)
        }
        return indices.map { samples[$0] }
    }

    private static func simplifyIndices(points: [MKMapPoint], maxPoints: Int) -> [Int]? {
        guard points.count > 2, maxPoints > 2 else { return nil }
        let bounds = points.reduce(MKMapRect.null) { rect, point in
            let pointRect = MKMapRect(origin: point, size: MKMapSize(width: 0.01, height: 0.01))
            return rect.isNull ? pointRect : rect.union(pointRect)
        }
        let diagonal = MKMapPoint(x: bounds.minX, y: bounds.minY)
            .distance(to: MKMapPoint(x: bounds.maxX, y: bounds.maxY))
        var low = 0.0
        var high = max(50.0, diagonal)
        var best: [Int]?

        for _ in 0..<12 {
            let mid = (low + high) / 2.0
            let indices = rdpIndices(points: points, epsilonMeters: mid)
            if indices.count > maxPoints {
                low = mid
            } else {
                best = indices
                high = mid
            }
        }

        guard let result = best, result.count >= 2 else { return nil }
        return result
    }

    private static func rdpIndices(points: [MKMapPoint], epsilonMeters: Double) -> [Int] {
        let count = points.count
        guard count > 2 else { return Array(points.indices) }
        var keep = Array(repeating: false, count: count)
        keep[0] = true
        keep[count - 1] = true

        func simplifyRange(_ start: Int, _ end: Int) {
            guard end - start > 1 else { return }
            var maxDistance = 0.0
            var index = -1
            let a = points[start]
            let b = points[end]
            for i in (start + 1)..<end {
                let d = perpendicularDistance(points[i], a, b)
                if d > maxDistance {
                    maxDistance = d
                    index = i
                }
            }
            if maxDistance > epsilonMeters, index != -1 {
                keep[index] = true
                simplifyRange(start, index)
                simplifyRange(index, end)
            }
        }

        simplifyRange(0, count - 1)
        return keep.enumerated().compactMap { $0.element ? $0.offset : nil }
    }

    private static func perpendicularDistance(_ point: MKMapPoint, _ start: MKMapPoint, _ end: MKMapPoint) -> Double {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return point.distance(to: start) }
        let t = max(0.0, min(1.0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared))
        let proj = MKMapPoint(x: start.x + t * dx, y: start.y + t * dy)
        return point.distance(to: proj)
    }

    private static func strideSample<T>(_ values: [T], maxPoints: Int) -> [T] {
        guard values.count > maxPoints, maxPoints > 2 else { return values }
        let strideBy = max(1, values.count / maxPoints)
        var sampled: [T] = []
        sampled.reserveCapacity(maxPoints + 2)
        for idx in stride(from: 0, to: values.count, by: strideBy) {
            sampled.append(values[idx])
        }
        if let last = values.last {
            sampled.append(last)
        }
        return sampled
    }
    
    func fetchCharges(for carId: Int, from: Date, to: Date) async throws -> [ChargeSession] {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                WITH agg AS (
                    SELECT cp.id AS charging_process_id,
                           COALESCE(MAX(ch.charge_energy_added), cp.charge_energy_added, 0) AS energy_added_kwh,
                           COALESCE(MAX(ch.battery_level), cp.end_battery_level) AS end_soc,
                           COALESCE(MAX(ch.date), cp.end_date) AS end_date,
                           COALESCE(MAX(ch.ideal_battery_range_km), cp.end_ideal_range_km) AS end_range_km,
                           MAX(ch.charger_power) AS charger_power_kw,
                           BOOL_OR(COALESCE(ch.fast_charger_present, FALSE) OR COALESCE(ch.fast_charger_type ILIKE '%supercharger%', FALSE)) AS is_dc
                    FROM charging_processes cp
                    LEFT JOIN charges ch ON ch.charging_process_id = cp.id
                    WHERE cp.car_id = $1
                    GROUP BY cp.id
                )
                SELECT cp.id,
                       cp.start_date,
                       COALESCE(agg.end_date, cp.end_date) AS end_date,
                       agg.energy_added_kwh,
                       cp.charge_energy_used,
                       cp.duration_min::float8 as duration_min,
                       cp.outside_temp_avg,
                       cp.start_battery_level,
                       COALESCE(agg.end_soc, cp.end_battery_level) AS end_battery_level,
                       agg.energy_added_kwh / NULLIF(cp.duration_min,0) * 60 AS rate_kmph,
                       agg.charger_power_kw,
                       agg.is_dc,
                       g.name as geofence,
                       a.name as address_name,
                       a.display_name as address
                FROM charging_processes cp
                LEFT JOIN agg ON agg.charging_process_id = cp.id
                LEFT JOIN geofences g ON g.id = cp.geofence_id
                LEFT JOIN addresses a ON a.id = cp.address_id
                WHERE cp.car_id = $1 AND cp.start_date >= $2 AND cp.start_date <= $3
                ORDER BY cp.start_date DESC
                """,
                [
                    PostgresData(int: carId),
                    PostgresData(date: from),
                    PostgresData(date: to)
                ]
            ).get()
            
            return result.rows.map { row in
                let access = row.makeRandomAccess()
                let startDate = access.date("start_date") ?? Date()
                let rawDuration = access.double("duration_min")
                let endDateFromDB = access.date("end_date")
                let durationSeconds: Double = {
                    if let endDateFromDB {
                        let delta = endDateFromDB.timeIntervalSince(startDate)
                        if delta > 0 { return delta }
                    }
                    guard let rawDuration, rawDuration > 0 else { return 0 }
                    if rawDuration > 1_440 { return rawDuration }
                    return rawDuration * 60.0
                }()
                let endDate = endDateFromDB ?? startDate.addingTimeInterval(durationSeconds)
                
                let energyAdded = access.double("energy_added_kwh") ?? 0
                let chargerPowerKW = access.double("charger_power_kw")
                let isDC = access.bool("is_dc") ?? ((chargerPowerKW ?? 0) >= 50)
                let addressName = access.string("address_name")
                
                return ChargeSession(
                    id: access.int("id") ?? 0,
                    carId: carId,
                    startDate: startDate,
                    endDate: endDate,
                    locationName: addressName,
                    address: access.string("address"),
                    geofence: access.string("geofence"),
                    isDC: isDC,
                    durationSeconds: durationSeconds,
                    energyAddedKWh: energyAdded,
                    energyUsedKWh: access.double("charge_energy_used"),
                    tempC: access.double("outside_temp_avg"),
                    startSoc: access.int("start_battery_level"),
                    endSoc: access.int("end_battery_level"),
                    startRatedRangeKm: nil,
                    endRatedRangeKm: nil,
                    chargeRateKmPerHour: access.double("rate_kmph"),
                    maxChargerPowerKW: chargerPowerKW
                )
            }
        }
    }

    func fetchChargeSamples(for chargeProcessId: Int) async throws -> [ChargeSample] {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT id,
                       date,
                       battery_level,
                       usable_battery_level,
                       charge_energy_added,
                       charger_power,
                       charger_voltage,
                       charger_actual_current,
                       charger_pilot_current,
                       charger_phases,
                       ideal_battery_range_km,
                       rated_battery_range_km,
                       outside_temp,
                       battery_heater_on,
                       battery_heater,
                       battery_heater_no_power,
                       not_enough_power_to_heat,
                       fast_charger_present,
                       fast_charger_brand,
                       fast_charger_type,
                       conn_charge_cable
                FROM charges
                WHERE charging_process_id = $1
                ORDER BY date ASC
                """,
                [PostgresData(int: chargeProcessId)]
            ).get()

            return result.rows.map { row in
                let access = row.makeRandomAccess()
                return ChargeSample(
                    id: access.int("id") ?? 0,
                    timestamp: access.date("date") ?? Date(),
                    batteryLevel: access.int("battery_level"),
                    usableBatteryLevel: access.int("usable_battery_level"),
                    chargeEnergyAddedKWh: access.double("charge_energy_added"),
                    chargerPowerKw: access.double("charger_power"),
                    chargerVoltage: access.double("charger_voltage"),
                    chargerActualCurrent: access.double("charger_actual_current"),
                    chargerPilotCurrent: access.double("charger_pilot_current"),
                    chargerPhases: access.int("charger_phases"),
                    idealRangeKm: access.double("ideal_battery_range_km"),
                    ratedRangeKm: access.double("rated_battery_range_km"),
                    outsideTempC: access.double("outside_temp"),
                    batteryHeaterOn: access.bool("battery_heater_on"),
                    batteryHeater: access.bool("battery_heater"),
                    batteryHeaterNoPower: access.bool("battery_heater_no_power"),
                    notEnoughPowerToHeat: access.bool("not_enough_power_to_heat"),
                    fastChargerPresent: access.bool("fast_charger_present"),
                    fastChargerBrand: access.string("fast_charger_brand"),
                    fastChargerType: access.string("fast_charger_type"),
                    chargeCable: access.string("conn_charge_cable")
                )
            }
        }
    }

    func fetchOldestDriveDate(carId: Int) async throws -> Date? {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT MIN(start_date) AS min_date
                FROM drives
                WHERE car_id = $1
                """,
                [PostgresData(int: carId)]
            ).get()
            return result.rows.first?.makeRandomAccess().date("min_date")
        }
    }

    func fetchOldestChargeDate(carId: Int) async throws -> Date? {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT MIN(start_date) AS min_date
                FROM charging_processes
                WHERE car_id = $1
                """,
                [PostgresData(int: carId)]
            ).get()
            return result.rows.first?.makeRandomAccess().date("min_date")
        }
    }
    
    // MARK: - Connection Helper
    
    private func withConnection<T>(_ action: @escaping (PostgresConnection) async throws -> T) async throws -> T {
        try await pool.withConnection(action)
    }
}

// MARK: - Helpers

private extension PostgresRandomAccessRow {
    nonisolated func int(_ column: String) -> Int? {
        contains(column) ? self[data: column].int : nil
    }
    
    nonisolated func double(_ column: String) -> Double? {
        guard contains(column) else { return nil }
        if let val = self[data: column].double { return val }
        if let intVal = self[data: column].int { return Double(intVal) }
        return nil
    }
    
    nonisolated func string(_ column: String) -> String? {
        contains(column) ? self[data: column].string : nil
    }
    
    nonisolated func bool(_ column: String) -> Bool? {
        contains(column) ? self[data: column].bool : nil
    }
    
    nonisolated func date(_ column: String) -> Date? {
        contains(column) ? self[data: column].date : nil
    }
}

private extension TeslaMateDBClient {
    func carEfficiencyWhPerKm(for carId: Int) async throws -> Double? {
        try await withConnection { conn in
            let result = try await conn.query(
                "SELECT efficiency FROM cars WHERE id = $1 LIMIT 1",
                [PostgresData(int: carId)]
            ).get()
            if let row = result.rows.first {
                let access = row.makeRandomAccess()
                if let efficiency = access.double("efficiency") {
                    if efficiency < 1.0 {
                        return efficiency * 1000 // assume kWh/km
                    } else {
                        return efficiency // already Wh/km
                    }
                }
            }
            return nil
        }
    }
    
    func latestOdometerKm(for carId: Int, before date: Date?) async throws -> Double? {
        try await withConnection { conn in
            let query: String
            let binds: [PostgresData]
            if let date {
                query = "SELECT odometer FROM positions WHERE car_id = $1 AND date <= $2 ORDER BY date DESC LIMIT 1"
                binds = [PostgresData(int: carId), PostgresData(date: date)]
            } else {
                query = "SELECT odometer FROM positions WHERE car_id = $1 ORDER BY date DESC LIMIT 1"
                binds = [PostgresData(int: carId)]
            }
            let result = try await conn.query(query, binds).get()
            let row = result.rows.first
            return row?.makeRandomAccess().double("odometer")
        }
    }
    
    func latestPosition(for carId: Int) async throws -> (batteryLevel: Double, idealRangeKm: Double, odometer: Double) {
        try await withConnection { conn in
            let result = try await conn.query(
                """
                SELECT battery_level, ideal_battery_range_km, odometer
                FROM positions
                WHERE car_id = $1
                ORDER BY date DESC
                LIMIT 1
                """,
                [PostgresData(int: carId)]
            ).get()
            guard let row = result.rows.first else { throw TeslaMateError.missingData }
            let access = row.makeRandomAccess()
            return (
                batteryLevel: access.double("battery_level") ?? 0,
                idealRangeKm: access.double("ideal_battery_range_km") ?? 0,
                odometer: access.double("odometer") ?? 0
            )
        }
    }
}
