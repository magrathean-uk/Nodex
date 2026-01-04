//
//  SwiftDataModels.swift
//  Teslatlas
//
//  SwiftData entity models for persistence

import Foundation
import SwiftData

@Model
final class CarEntity {
    @Attribute(.unique) var id: Int
    var name: String
    var model: String
    var vin: String?
    var firmwareVersion: String?
    var efficiencyWhPerKm: Double?
    // Current Status
    var batteryLevel: Int = 0
    var estimatedRangeKm: Double = 0.0
    var odometerKm: Double = 0.0
    var isCharging: Bool = false
    var shiftState: String?
    // User Configurable Settings
    var originalBatteryCapacity: Double?
    
    @Relationship(deleteRule: .cascade) var drives: [DriveEntity]?
    @Relationship(deleteRule: .cascade) var charges: [ChargeSessionEntity]?
    @Relationship(deleteRule: .cascade) var batterySnapshots: [BatteryHealthSnapshotEntity]?
    
    init(id: Int, name: String, model: String, vin: String? = nil, firmwareVersion: String? = nil, efficiencyWhPerKm: Double? = nil, originalBatteryCapacity: Double? = nil) {
        self.id = id
        self.name = name
        self.model = model
        self.vin = vin
        self.firmwareVersion = firmwareVersion
        self.efficiencyWhPerKm = efficiencyWhPerKm
        self.originalBatteryCapacity = originalBatteryCapacity
    }
    
    func toDomain() -> Car {
        Car(
            id: id,
            name: name,
            model: model,
            vin: vin,
            firmwareVersion: firmwareVersion,
            efficiencyWhPerKm: efficiencyWhPerKm
        )
    }
}

@Model
final class DriveEntity {
    @Attribute(.unique) var id: Int
    var carId: Int
    var startDate: Date
    var endDate: Date
    var distanceKm: Double
    var durationSeconds: Double
    var avgSpeedKph: Double?
    var maxSpeedKph: Double?
    var energyUsedKWh: Double?
    var efficiencyWhPerKm: Double?
    var startAddress: String?
    var endAddress: String?
    var startGeofence: String?
    var endGeofence: String?
    var startLatitude: Double?
    var startLongitude: Double?
    var endLatitude: Double?
    var endLongitude: Double?
    var encodedPolyline: Data? // compressed polyline string data
    var outsideTempAvgC: Double?
    var startSoc: Int?
    var endSoc: Int?
    var startRatedRangeKm: Double?
    var endRatedRangeKm: Double?

    #Index([\DriveEntity.carId, \DriveEntity.startDate])
    
    init(id: Int, carId: Int, startDate: Date, endDate: Date, distanceKm: Double, durationSeconds: Double) {
        self.id = id
        self.carId = carId
        self.startDate = startDate
        self.endDate = endDate
        self.distanceKm = distanceKm
        self.durationSeconds = durationSeconds
    }

    func toDomain() -> Drive {
        Drive(
            id: id,
            carId: carId,
            startDate: startDate,
            endDate: endDate,
            distanceKm: distanceKm,
            durationSeconds: durationSeconds,
            avgSpeedKph: avgSpeedKph,
            maxSpeedKph: maxSpeedKph,
            energyUsedKWh: energyUsedKWh,
            efficiencyWhPerKm: efficiencyWhPerKm,
            startAddress: startAddress,
            endAddress: endAddress,
            startGeofence: startGeofence,
            endGeofence: endGeofence,
            startLatitude: startLatitude,
            startLongitude: startLongitude,
            endLatitude: endLatitude,
            endLongitude: endLongitude,
            encodedPolyline: encodedPolyline.flatMap { String(data: $0, encoding: .utf8) },
            outsideTempAvgC: outsideTempAvgC,
            startSoc: startSoc,
            endSoc: endSoc,
            startRatedRangeKm: startRatedRangeKm,
            endRatedRangeKm: endRatedRangeKm
        )
    }
}

@Model
final class ChargeSessionEntity {
    @Attribute(.unique) var id: Int
    var carId: Int
    var startDate: Date
    var endDate: Date
    var locationName: String?
    var address: String?
    var geofence: String?
    var isDC: Bool
    var durationSeconds: Double
    var energyAddedKWh: Double
    var energyUsedKWh: Double?
    var tempC: Double?
    var startSoc: Int?
    var endSoc: Int?
    var startRatedRangeKm: Double?
    var endRatedRangeKm: Double?
    var chargeRateKmPerHour: Double?
    var maxChargerPowerKW: Double?

    #Index([\ChargeSessionEntity.carId, \ChargeSessionEntity.startDate])
    
    init(id: Int, carId: Int, startDate: Date, endDate: Date, isDC: Bool, durationSeconds: Double, energyAddedKWh: Double) {
        self.id = id
        self.carId = carId
        self.startDate = startDate
        self.endDate = endDate
        self.isDC = isDC
        self.durationSeconds = durationSeconds
        self.energyAddedKWh = energyAddedKWh
    }

    func toDomain() -> ChargeSession {
        ChargeSession(
            id: id,
            carId: carId,
            startDate: startDate,
            endDate: endDate,
            locationName: locationName,
            address: address,
            geofence: geofence,
            isDC: isDC,
            durationSeconds: durationSeconds,
            energyAddedKWh: energyAddedKWh,
            energyUsedKWh: energyUsedKWh,
            tempC: tempC,
            startSoc: startSoc,
            endSoc: endSoc,
            startRatedRangeKm: startRatedRangeKm,
            endRatedRangeKm: endRatedRangeKm,
            chargeRateKmPerHour: chargeRateKmPerHour,
            maxChargerPowerKW: maxChargerPowerKW
        )
    }
}

@Model
final class BatteryHealthSnapshotEntity {
    var id: UUID
    var carId: Int
    var timestamp: Date
    var usableKWh: Double
    var nominalKWh: Double
    var capacityRatio: Double
    var maxRangeKm: Double
    var rangeLostKm: Double
    var odometerKm: Double

    #Index([\BatteryHealthSnapshotEntity.carId, \BatteryHealthSnapshotEntity.timestamp])
    
    init(id: UUID = UUID(), carId: Int, timestamp: Date, usableKWh: Double, nominalKWh: Double, capacityRatio: Double, maxRangeKm: Double, rangeLostKm: Double, odometerKm: Double) {
        self.id = id
        self.carId = carId
        self.timestamp = timestamp
        self.usableKWh = usableKWh
        self.nominalKWh = nominalKWh
        self.capacityRatio = capacityRatio
        self.maxRangeKm = maxRangeKm
        self.rangeLostKm = rangeLostKm
        self.odometerKm = odometerKm
    }

    func toDomain() -> BatteryHealth {
        BatteryHealth(
            carId: carId,
            timestamp: timestamp,
            usableKWh: usableKWh,
            nominalKWh: nominalKWh,
            capacityRatio: capacityRatio,
            maxRangeKm: maxRangeKm,
            rangeLostKm: rangeLostKm,
            odometerKm: odometerKm
        )
    }
}

@Model
final class LocationVisitEntity {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var carId: Int
    var address: String
    var geofence: String?
    var city: String?
    var state: String?
    var country: String?
    var latitude: Double?
    var longitude: Double?

    #Index([\LocationVisitEntity.carId, \LocationVisitEntity.timestamp])
    
    init(id: UUID = UUID(), timestamp: Date, carId: Int, address: String) {
        self.id = id
        self.timestamp = timestamp
        self.carId = carId
        self.address = address
    }

    func toDomain() -> LocationVisit {
        LocationVisit(
            id: id,
            timestamp: timestamp,
            carId: carId,
            address: address,
            geofence: geofence,
            city: city,
            state: state,
            country: country,
            latitude: latitude,
            longitude: longitude
        )
    }
}

@Model
final class SyncStateEntity {
    @Attribute(.unique) var id: String
    var lastDriveSyncDate: Date?
    var lastChargeSyncDate: Date?
    var lastBatterySnapshotDate: Date?
    var lastFullSyncDate: Date?
    
    init(id: String = "default") {
        self.id = id
    }
}
