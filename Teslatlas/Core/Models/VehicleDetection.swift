import Foundation

struct DetectedVehicle: Equatable {
    enum Confidence: String {
        case high
        case medium
        case low
    }

    let modelId: String?
    let year: Int?
    let trimId: String?
    let confidence: Confidence
    let sourceNote: String?
}

enum VehicleDetector {
    static func detect(from car: Car?) -> DetectedVehicle {
        guard let car else {
            return DetectedVehicle(modelId: nil, year: nil, trimId: nil, confidence: .low, sourceNote: nil)
        }

        let catalog = VehicleCatalogLoader.shared
        let descriptor = [car.model, car.name].joined(separator: " ")
        let modelId = detectModelId(from: descriptor)
        let year = vinYear(from: car.vin) ?? inferYearFallback()
        let trimId = detectTrimId(from: descriptor, modelId: modelId, year: year, catalog: catalog)
            ?? bestTrimIdMatch(from: descriptor, modelId: modelId, year: year, catalog: catalog)

        let confidence: DetectedVehicle.Confidence = {
            if modelId != nil && year != nil && trimId != nil { return .high }
            if modelId != nil && (year != nil || trimId != nil) { return .medium }
            return .low
        }()

        let sourceNote = String(localized: "Detected from TeslaMate", locale: AppLocalization.locale)

        return DetectedVehicle(modelId: modelId, year: year, trimId: trimId, confidence: confidence, sourceNote: sourceNote)
    }

    private static func detectModelId(from string: String) -> String? {
        let lower = string.lowercased()
        if lower.contains("cybertruck") { return "cybertruck" }
        if lower.contains("model 3") || lower.contains("model3") || lower.contains(" 3") { return "model3" }
        if lower.contains("model y") || lower.contains("modely") || lower.contains(" y") { return "modely" }
        if lower.contains("model s") || lower.contains("models") || lower.contains(" s") { return "models" }
        if lower.contains("model x") || lower.contains("modelx") || lower.contains(" x") { return "modelx" }
        return nil
    }

    private static func detectTrimId(
        from string: String,
        modelId: String?,
        year: Int?,
        catalog: VehicleCatalogLoader
    ) -> String? {
        guard let modelId else { return nil }
        let lower = string.lowercased()
        let trimmed = lower.replacingOccurrences(of: "-", with: " ")

        if trimmed.contains("cyberbeast") { return "cyberbeast" }
        if trimmed.contains("plaid") { return "plaid" }
        if trimmed.contains("performance") || trimmed.contains("perf") || trimmed.hasPrefix("p ") { return "performance" }

        let isLongRange = trimmed.contains("long range") || trimmed.contains("lr")
        let isRwd = trimmed.contains("rwd") || trimmed.contains("rear wheel") || trimmed.contains("rear-wheel")
        let isAwd = trimmed.contains("awd") || trimmed.contains("all wheel") || trimmed.contains("all-wheel")
        let isStandard = trimmed.contains("standard") || trimmed.contains("standard range") || trimmed.contains("sr")

        if modelId == "cybertruck" {
            if trimmed.contains("long range") && isRwd { return "long_range_rwd" }
            if isAwd { return "awd" }
        }

        if isStandard {
            let trims = catalog.trims(for: modelId, year: year ?? catalog.years(for: modelId).last ?? 2024)
            if let match = trims.first(where: { $0.id.contains("standard") || $0.id.contains("rwd") }) {
                return match.id
            }
        }

        if isLongRange {
            if isRwd { return "long_range_rwd" }
            if isAwd { return "long_range_awd" }
            if modelId == "models" || modelId == "modelx" { return "long_range" }
            return "long_range_awd"
        }

        if isRwd {
            let trims = catalog.trims(for: modelId, year: year ?? catalog.years(for: modelId).last ?? 2024)
            if let match = trims.first(where: { $0.id.contains("rwd") }) {
                return match.id
            }
        }

        if isAwd {
            let trims = catalog.trims(for: modelId, year: year ?? catalog.years(for: modelId).last ?? 2024)
            if let match = trims.first(where: { $0.id.contains("awd") }) {
                return match.id
            }
        }

        return nil
    }

    static func bestTrimIdMatch(
        from string: String,
        modelId: String?,
        year: Int?,
        catalog: VehicleCatalogLoader
    ) -> String? {
        guard let modelId else { return nil }
        let targetYear = year ?? catalog.years(for: modelId).last ?? Calendar.current.component(.year, from: Date())
        let trims = catalog.trims(for: modelId, year: targetYear)
        guard !trims.isEmpty else { return nil }

        let normalized = normalize(string)
        let hasPlaid = normalized.contains("plaid")
        let hasPerformance = normalized.contains("performance") || normalized.contains("perf")
        let hasLongRange = normalized.contains("long range") || normalized.contains("lr")
        let hasStandard = normalized.contains("standard range") || normalized.contains("standard") || normalized.contains("sr")
        let hasRwd = normalized.contains("rwd") || normalized.contains("rear wheel") || normalized.contains("rear-wheel")
        let hasAwd = normalized.contains("awd") || normalized.contains("all wheel") || normalized.contains("all-wheel")
        let hasCyberbeast = normalized.contains("cyberbeast")

        let scored = trims.map { trim -> (VehicleTrim, Int) in
            var score = 0
            let trimText = normalize(trim.display)
            let trimId = trim.id.lowercased()

            if hasCyberbeast, trimId.contains("cyberbeast") { score += 6 }
            if hasPlaid, trimId == "plaid" { score += 6 }
            if hasPerformance, trimId.contains("performance") { score += 5 }
            if hasLongRange, trimId.contains("long_range") || trimId.contains("long range") { score += 4 }
            if hasStandard, trimId.contains("standard") { score += 3 }
            if hasRwd, trim.drive.uppercased().contains("RWD") { score += 3 }
            if hasAwd, trim.drive.uppercased().contains("AWD") { score += 3 }
            if normalized.contains(trimText) { score += 4 }
            if normalized.contains(trimId.replacingOccurrences(of: "_", with: " ")) { score += 2 }

            return (trim, score)
        }

        guard let best = scored.sorted(by: { $0.1 > $1.1 }).first, best.1 > 0 else {
            return nil
        }
        return best.0.id
    }

    private static func normalize(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
    }

    static func vinYear(from vin: String?) -> Int? {
        guard let vin, vin.count >= 10 else { return nil }
        let index = vin.index(vin.startIndex, offsetBy: 9)
        let code = vin[index]
        let map: [Character: Int] = [
            "A": 2010,
            "B": 2011,
            "C": 2012,
            "D": 2013,
            "E": 2014,
            "F": 2015,
            "G": 2016,
            "H": 2017,
            "J": 2018,
            "K": 2019,
            "L": 2020,
            "M": 2021,
            "N": 2022,
            "P": 2023,
            "R": 2024,
            "S": 2025,
            "T": 2026,
            "V": 2027,
            "W": 2028,
            "X": 2029,
            "Y": 2030
        ]
        let currentYear = Calendar.current.component(.year, from: Date())
        guard let year = map[code] else { return nil }
        return min(year, currentYear)
    }

    private static func inferYearFallback() -> Int? {
        let currentYear = Calendar.current.component(.year, from: Date())
        return currentYear
    }
}
