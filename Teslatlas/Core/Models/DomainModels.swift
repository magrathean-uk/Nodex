//
//  DomainModels.swift
//  Teslatlas
//
//  Lightweight domain models used across networking + UI.
//

import Foundation
import CoreLocation

struct GlobalSettings: Codable, Equatable {
    let unitOfLength: String
    let unitOfTemperature: String
    let currency: String
    let timezone: String
}

struct Car: Identifiable, Codable, Equatable {
    let id: Int
    let name: String
    let model: String
    let vin: String?
    let firmwareVersion: String?
    let efficiencyWhPerKm: Double?
}

struct CarStatus: Codable, Equatable {
    enum State: String, Codable, CaseIterable {
        case driving
        case charging
        case supercharging
        case parked
        case online
        case asleep
        case offline
        case suspended
    }

    let carId: Int
    let timestamp: Date
    let state: State
    let batteryLevel: Int
    let usableBatteryLevel: Int?
    let estimatedRangeKm: Double
    let idealRangeKm: Double?
    let odometer: Double
    let insideTempC: Double?
    let outsideTempC: Double?
    let firmwareVersion: String?
    let isClimateOn: Bool
    let isCharging: Bool
    let chargeEnergyAdded: Double?
    let chargeLimitSoc: Int?
}

struct StateSegment: Identifiable, Equatable {
    let id = UUID()
    let state: CarStatus.State
    let durationSeconds: Double
}

struct BatteryHealth: Codable, Equatable {
    let carId: Int
    let timestamp: Date
    let usableKWh: Double
    let nominalKWh: Double
    let capacityRatio: Double
    let maxRangeKm: Double
    let rangeLostKm: Double
    let odometerKm: Double
}

struct Drive: Identifiable, Codable, Equatable {
    let id: Int
    let carId: Int
    let startDate: Date
    let endDate: Date
    let distanceKm: Double
    let durationSeconds: Double
    let avgSpeedKph: Double?
    let maxSpeedKph: Double?
    let energyUsedKWh: Double?
    let efficiencyWhPerKm: Double?
    let startAddress: String?
    let endAddress: String?
    let startGeofence: String?
    let endGeofence: String?
    let startLatitude: Double?
    let startLongitude: Double?
    let endLatitude: Double?
    let endLongitude: Double?
    let encodedPolyline: String?
    let outsideTempAvgC: Double?
    let startSoc: Int?
    let endSoc: Int?
    let startRatedRangeKm: Double?
    let endRatedRangeKm: Double?

    static func compactLocationName(geofence: String?, address: String?) -> String {
        if let geofence, !geofence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return geofence
        }
        if let address, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return address
        }
        return String(localized: "Unknown", locale: AppLocalization.locale)
    }

    nonisolated static func decodePolylinePoints(_ encoded: String) -> [SIMD2<Double>] {
        decodePolyline(encoded).map { SIMD2($0.latitude, $0.longitude) }
    }

    nonisolated static func decodePolyline(_ encoded: String) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        let chars = Array(encoded.utf8)
        var index = 0
        var latitude = 0
        var longitude = 0

        func nextValue() -> Int? {
            var result = 0
            var shift = 0
            var byte = 0

            repeat {
                guard index < chars.count else { return nil }
                byte = Int(chars[index]) - 63
                index += 1
                result |= (byte & 0x1F) << shift
                shift += 5
            } while byte >= 0x20

            return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
        }

        while index < chars.count {
            guard let deltaLat = nextValue(),
                  let deltaLon = nextValue() else { break }
            latitude += deltaLat
            longitude += deltaLon
            let lat = Double(latitude) / 1e5
            let lon = Double(longitude) / 1e5
            coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }

        return coords
    }

    nonisolated static func encodePolyline(_ coords: [CLLocationCoordinate2D]) -> String {
        var lastLat = 0
        var lastLon = 0
        var result = ""

        for coord in coords {
            let lat = Int(round(coord.latitude * 1e5))
            let lon = Int(round(coord.longitude * 1e5))
            let deltaLat = lat - lastLat
            let deltaLon = lon - lastLon
            lastLat = lat
            lastLon = lon
            result.append(encodeValue(deltaLat))
            result.append(encodeValue(deltaLon))
        }
        return result
    }

    nonisolated private static func encodeValue(_ value: Int) -> String {
        var value = value < 0 ? ~(value << 1) : (value << 1)
        var encoded = ""
        while value >= 0x20 {
            let char = (0x20 | (value & 0x1F)) + 63
            encoded.append(Character(UnicodeScalar(char)!))
            value >>= 5
        }
        let char = value + 63
        encoded.append(Character(UnicodeScalar(char)!))
        return encoded
    }
}

struct TraceSegment: Codable, Equatable {
    let startLatitude: Double
    let startLongitude: Double
    let endLatitude: Double
    let endLongitude: Double
    let count: Int

    var startCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: startLatitude, longitude: startLongitude)
    }

    var endCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: endLatitude, longitude: endLongitude)
    }
}

struct GeoBounds: Hashable, Codable, Sendable {
    let minLatitude: Double
    let maxLatitude: Double
    let minLongitude: Double
    let maxLongitude: Double

    nonisolated init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        let minLat = min(minLatitude, maxLatitude)
        let maxLat = max(minLatitude, maxLatitude)
        let minLon = min(minLongitude, maxLongitude)
        let maxLon = max(minLongitude, maxLongitude)
        self.minLatitude = minLat
        self.maxLatitude = maxLat
        self.minLongitude = minLon
        self.maxLongitude = maxLon
    }

    nonisolated func clamped() -> GeoBounds {
        let minLat = max(-90.0, minLatitude)
        let maxLat = min(90.0, maxLatitude)
        let minLon = max(-180.0, minLongitude)
        let maxLon = min(180.0, maxLongitude)
        return GeoBounds(minLatitude: minLat, maxLatitude: maxLat, minLongitude: minLon, maxLongitude: maxLon)
    }
}

struct ChargeSession: Identifiable, Codable, Equatable {
    let id: Int
    let carId: Int
    let startDate: Date
    let endDate: Date
    let locationName: String?
    let address: String?
    let geofence: String?
    let isDC: Bool
    let durationSeconds: Double
    let energyAddedKWh: Double
    let energyUsedKWh: Double?
    let tempC: Double?
    let startSoc: Int?
    let endSoc: Int?
    let startRatedRangeKm: Double?
    let endRatedRangeKm: Double?
    let chargeRateKmPerHour: Double?
    let maxChargerPowerKW: Double?

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .pad
        return formatter
    }()

    var displayLocation: String {
        if let geofence, !geofence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return geofence
        }
        if let locationName, !locationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return locationName
        }
        if let address, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return address
        }
        return String(localized: "Unknown location", locale: AppLocalization.locale)
    }

    var chargeType: String {
        isDC ? "DC" : "AC"
    }

    var durationFormatted: String {
        let formatter = Self.durationFormatter
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = AppLocalization.locale
        formatter.calendar = calendar
        return formatter.string(from: durationSeconds) ?? "—"
    }
}

struct ChargeSample: Identifiable, Codable, Equatable {
    let id: Int
    let timestamp: Date
    let batteryLevel: Int?
    let usableBatteryLevel: Int?
    let chargeEnergyAddedKWh: Double?
    let chargerPowerKw: Double?
    let chargerVoltage: Double?
    let chargerActualCurrent: Double?
    let chargerPilotCurrent: Double?
    let chargerPhases: Int?
    let idealRangeKm: Double?
    let ratedRangeKm: Double?
    let outsideTempC: Double?
    let batteryHeaterOn: Bool?
    let batteryHeater: Bool?
    let batteryHeaterNoPower: Bool?
    let notEnoughPowerToHeat: Bool?
    let fastChargerPresent: Bool?
    let fastChargerBrand: String?
    let fastChargerType: String?
    let chargeCable: String?
}

struct ChargingStats: Equatable {
    let numberOfCharges: Int
    let totalEnergyAddedKWh: Double
    let acEnergyKWh: Double
    let dcEnergyKWh: Double
    let acDurationSeconds: Double
    let dcDurationSeconds: Double
}

struct LocationVisit: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let carId: Int
    let address: String
    let geofence: String?
    let city: String?
    let state: String?
    let country: String?
    let latitude: Double?
    let longitude: Double?
}

struct TripSummary: Equatable {
    let periodStart: Date
    let periodEnd: Date
    let totalDistanceKm: Double
    let totalDrivingSeconds: Double
    let totalChargingACSeconds: Double
    let totalChargingDCSeconds: Double
    let totalParkedSeconds: Double
    let avgSpeedKph: Double
    let avgSpeedExcludingBreaks: Double
    let netConsumptionWhPerKm: Double
    let grossConsumptionWhPerKm: Double
    let totalEnergyUsedKWh: Double
    let totalEnergyAddedKWh: Double
    let numberOfDrives: Int
    let numberOfCharges: Int
}

struct LocationStats: Equatable {
    let numberOfAddresses: Int
    let numberOfCities: Int
    let numberOfStates: Int
    let numberOfCountries: Int
    let topCities: [CityCount]
    let recentVisits: [LocationVisit]
}

struct CityCount: Codable, Equatable {
    let city: String
    let count: Int
}
