//
//  TeslaBatteryConfig.swift
//  Teslatlas
//
//  Comprehensive Tesla battery configurations by model, year, and trim
//  All values are USABLE capacity at ~100% SoC (not nominal/marketing size)

import Foundation

struct TeslaBatteryOption: Codable, Identifiable, Hashable {
    var id: String { "\(model)_\(trim)_\(usableCapacityKWh)" }
    let model: String
    let trim: String
    let batteryTechnology: String
    let usableCapacityKWh: Double
    let years: ClosedRange<Int>
}

struct TeslaBatteryConfig {
    // Comprehensive battery specifications based on user provided data
    static let specifications: [TeslaBatteryOption] = [
        // MARK: - Model S
        TeslaBatteryOption(model: "Model S", trim: "40", batteryTechnology: "18650 NCA (Software Locked 60 Pack)", usableCapacityKWh: 38.0, years: 2012...2013),
        TeslaBatteryOption(model: "Model S", trim: "60 / 60D", batteryTechnology: "18650 NCA", usableCapacityKWh: 62.4, years: 2012...2015),
        TeslaBatteryOption(model: "Model S", trim: "85 / P85 / 85D / P85D", batteryTechnology: "18650 NCA", usableCapacityKWh: 77.5, years: 2012...2015),
        TeslaBatteryOption(model: "Model S", trim: "70D", batteryTechnology: "18650 NCA", usableCapacityKWh: 68.8, years: 2015...2016),
        TeslaBatteryOption(model: "Model S", trim: "75 / 75D", batteryTechnology: "18650 NCA", usableCapacityKWh: 72.6, years: 2016...2017),
        TeslaBatteryOption(model: "Model S", trim: "90 / 90D / P90D", batteryTechnology: "18650 NCA+Silicon", usableCapacityKWh: 81.8, years: 2015...2017),
        TeslaBatteryOption(model: "Model S", trim: "100D / P100D / Long Range / Performance", batteryTechnology: "18650 NCA (Refined)", usableCapacityKWh: 98.4, years: 2017...2020),
        TeslaBatteryOption(model: "Model S", trim: "Long Range", batteryTechnology: "18650 NCA (Palladium)", usableCapacityKWh: 95.0, years: 2021...2025),
        TeslaBatteryOption(model: "Model S", trim: "Plaid", batteryTechnology: "18650 NCA (Palladium)", usableCapacityKWh: 95.0, years: 2021...2025),
        
        // MARK: - Model X
        TeslaBatteryOption(model: "Model X", trim: "60D", batteryTechnology: "18650 NCA (Software Locked 75 Pack)", usableCapacityKWh: 62.4, years: 2016...2017),
        TeslaBatteryOption(model: "Model X", trim: "75D", batteryTechnology: "18650 NCA", usableCapacityKWh: 72.6, years: 2016...2019),
        TeslaBatteryOption(model: "Model X", trim: "90D", batteryTechnology: "18650 NCA+Silicon", usableCapacityKWh: 81.8, years: 2016...2017),
        TeslaBatteryOption(model: "Model X", trim: "100D / Long Range / Performance", batteryTechnology: "18650 NCA (Refined)", usableCapacityKWh: 98.4, years: 2017...2020),
        TeslaBatteryOption(model: "Model X", trim: "Long Range", batteryTechnology: "18650 NCA (Palladium)", usableCapacityKWh: 95.0, years: 2021...2025),
        TeslaBatteryOption(model: "Model X", trim: "Plaid", batteryTechnology: "18650 NCA (Palladium)", usableCapacityKWh: 95.0, years: 2021...2025),
        
        // MARK: - Model 3
        TeslaBatteryOption(model: "Model 3", trim: "Long Range RWD", batteryTechnology: "2170 NCA", usableCapacityKWh: 75.0, years: 2017...2018),
        TeslaBatteryOption(model: "Model 3", trim: "Mid Range", batteryTechnology: "2170 NCA (Lemur)", usableCapacityKWh: 62.0, years: 2018...2019),
        TeslaBatteryOption(model: "Model 3", trim: "Standard Range / SR", batteryTechnology: "2170 NCA (Software Locked)", usableCapacityKWh: 51.0, years: 2019...2020),
        TeslaBatteryOption(model: "Model 3", trim: "Standard Range Plus (SR+)", batteryTechnology: "2170 NCA", usableCapacityKWh: 52.5, years: 2019...2020),
        TeslaBatteryOption(model: "Model 3", trim: "Standard Range Plus (MIC)", batteryTechnology: "LFP (CATL ~55 kWh Gross)", usableCapacityKWh: 52.5, years: 2021...2021),
        TeslaBatteryOption(model: "Model 3", trim: "RWD", batteryTechnology: "LFP 60 (CATL)", usableCapacityKWh: 57.5, years: 2022...2023),
        TeslaBatteryOption(model: "Model 3", trim: "RWD (Highland)", batteryTechnology: "LFP 60 (CATL)", usableCapacityKWh: 57.5, years: 2023...2025),
        TeslaBatteryOption(model: "Model 3", trim: "Long Range AWD / Performance", batteryTechnology: "2170 NCA", usableCapacityKWh: 75.0, years: 2017...2020),
        TeslaBatteryOption(model: "Model 3", trim: "Long Range AWD / Performance (Panasonic)", batteryTechnology: "2170 NCA (82 kWh Gross)", usableCapacityKWh: 79.0, years: 2021...2025),
        TeslaBatteryOption(model: "Model 3", trim: "Long Range AWD (LG)", batteryTechnology: "2170 NMC (78 kWh Gross)", usableCapacityKWh: 75.0, years: 2021...2025),
        TeslaBatteryOption(model: "Model 3", trim: "Standard", batteryTechnology: "RWD 2170 NMC", usableCapacityKWh: 69.5, years: 2026...2026), // Future placeholder
        
        // MARK: - Model Y
        TeslaBatteryOption(model: "Model Y", trim: "Standard Range RWD", batteryTechnology: "2170 NCA", usableCapacityKWh: 53.5, years: 2021...2021),
        TeslaBatteryOption(model: "Model Y", trim: "RWD", batteryTechnology: "LFP 60 (CATL/BYD)", usableCapacityKWh: 57.0, years: 2022...2025),
        TeslaBatteryOption(model: "Model Y", trim: "Long Range AWD / Performance", batteryTechnology: "2170 NCA/NMC", usableCapacityKWh: 75.0, years: 2020...2025),
        TeslaBatteryOption(model: "Model Y", trim: "AWD (Texas Structural)", batteryTechnology: "4680 Structural", usableCapacityKWh: 67.5, years: 2022...2023),
        TeslaBatteryOption(model: "Model Y", trim: "Standard", batteryTechnology: "RWD 2170 NMC", usableCapacityKWh: 69.5, years: 2026...2026),
        
        // MARK: - Cybertruck
        TeslaBatteryOption(model: "Cybertruck", trim: "AWD / Cyberbeast", batteryTechnology: "4680 Gen 2 Structural", usableCapacityKWh: 120.0, years: 2024...2025),
        TeslaBatteryOption(model: "Cybertruck", trim: "Long Range RWD", batteryTechnology: "4680 Gen 2 Structural", usableCapacityKWh: 120.0, years: 2025...2025),
        TeslaBatteryOption(model: "Cybertruck", trim: "AWD / Cyberbeast with Range Extender", batteryTechnology: "4680 Structural + 4680 RE Pack", usableCapacityKWh: 167.0, years: 2024...2025),
    ]
    
    // Get unique available years for a given model
    static func getAvailableYears(for model: String) -> [Int] {
        let years = specifications
            .filter { $0.model == model }
            .flatMap { Array($0.years) }
        
        return Array(Set(years)).sorted()
    }
    
    // Get battery options for a specific model and year
    static func getOptions(for model: String, year: Int) -> [TeslaBatteryOption] {
        return specifications.filter { spec in
            spec.model == model && spec.years.contains(year)
        }
    }

    static func option(for id: String?) -> TeslaBatteryOption? {
        guard let id else { return nil }
        return specifications.first(where: { $0.id == id })
    }

    static func option(for model: String, year: Int, usableCapacity: Double) -> TeslaBatteryOption? {
        let options = getOptions(for: model, year: year)
        return options.first(where: { abs($0.usableCapacityKWh - usableCapacity) < 0.6 })
    }
}

struct VehicleConfiguration: Codable {
    let model: String
    let year: Int
    let batterySize: Double
    let customBatterySize: Double?
    let selectedOptionId: String?
    let vin: String?
    let carId: Int?
    
    var effectiveBatterySize: Double {
        customBatterySize ?? batterySize
    }

    func matches(car: Car?) -> Bool {
        guard let car else { return false }
        if let vin, let carVin = car.vin, vin == carVin {
            return true
        }
        if let carId, carId == car.id {
            return true
        }
        return false
    }
}

extension TeslaBatteryOption {
    enum TrimGroup: String, CaseIterable {
        case standard
        case longRange
        case performance
        case rwd
        case other
    }

    var trimGroup: TrimGroup {
        let lower = trim.lowercased()
        if lower.contains("performance") || lower.contains("perf") { return .performance }
        if lower.contains("long range") || lower.contains("lr") { return .longRange }
        if lower.contains("standard") || lower.contains("sr") { return .standard }
        if lower.contains("rwd") { return .rwd }
        return .other
    }

    var trimDisplayName: String {
        if trim.contains(" / ") {
            return trim.components(separatedBy: " / ").first ?? trim
        }
        return trim
    }
}
