//
//  UnitsPreference.swift
//  Teslatlas
//
//  Units preference management based on user region

import Foundation
import SwiftUI

@MainActor
@Observable
class UnitsPreference {
    static let shared = UnitsPreference()
    
    private var isApplyingDefaults = false
    
    enum DistanceUnit: String, Codable, CaseIterable {
        case kilometers = "km"
        case miles = "mi"
        
        var displayName: String {
            switch self {
            case .kilometers: return String(localized: "Kilometers", locale: AppLocalization.locale)
            case .miles: return String(localized: "Miles", locale: AppLocalization.locale)
            }
        }
    }
    
    enum TemperatureUnit: String, Codable, CaseIterable {
        case celsius = "C"
        case fahrenheit = "F"
        
        var displayName: String {
            switch self {
            case .celsius: return String(localized: "Celsius", locale: AppLocalization.locale)
            case .fahrenheit: return String(localized: "Fahrenheit", locale: AppLocalization.locale)
            }
        }
    }
    
    // Stored preferences
    var distanceUnit: DistanceUnit {
        willSet {
            UserDefaults.standard.set(newValue.rawValue, forKey: "distanceUnit")
            if !isApplyingDefaults {
                userOverrodeUnits = true
            }
        }
    }
    
    var temperatureUnit: TemperatureUnit {
        willSet {
            UserDefaults.standard.set(newValue.rawValue, forKey: "temperatureUnit")
        }
    }
    
    var showGrossConsumption: Bool {
        willSet {
            UserDefaults.standard.set(newValue, forKey: "showGrossConsumption")
        }
    }
    
    enum OverviewDataRange: String, Codable, CaseIterable {
        case twentyFourHours = "24h"
        case sevenDays = "7d"
        case thirtyDays = "30d"
        
        var displayName: String {
            switch self {
            case .twentyFourHours: return String(localized: "24 Hours", locale: AppLocalization.locale)
            case .sevenDays: return String(localized: "7 Days", locale: AppLocalization.locale)
            case .thirtyDays: return String(localized: "30 Days", locale: AppLocalization.locale)
            }
        }
    }
    
    enum AppTheme: String, Codable, CaseIterable {
        case device = "Device"
        case light = "Light"
        case dark = "Dark (OLED)"
        
        var displayName: String {
            String(localized: String.LocalizationValue(rawValue), locale: AppLocalization.locale)
        }
        
        var colorScheme: ColorScheme? {
            switch self {
            case .device: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
    }
    
    var overviewDataRange: OverviewDataRange {
        willSet {
            UserDefaults.standard.set(newValue.rawValue, forKey: "overviewDataRange")
        }
    }
    
    var appTheme: AppTheme {
        willSet {
            UserDefaults.standard.set(newValue.rawValue, forKey: "appTheme")
        }
    }
    
    var userOverrodeUnits: Bool {
        willSet {
            UserDefaults.standard.set(newValue, forKey: "userOverrodeUnits")
        }
    }
    
    private init() {
        isApplyingDefaults = true
        // Load from UserDefaults or detect from region
        let detectedDistance = UnitsPreference.detectDistanceUnitFromRegion()
        let detectedTemp = UnitsPreference.detectTemperatureUnitFromRegion()
        
        // Initialize all stored properties before any potentially trigger willSet
        distanceUnit = UserDefaults.standard.string(forKey: "distanceUnit")
            .flatMap { DistanceUnit(rawValue: $0) } ?? detectedDistance
        
        temperatureUnit = UserDefaults.standard.string(forKey: "temperatureUnit")
            .flatMap { TemperatureUnit(rawValue: $0) } ?? detectedTemp
        
        showGrossConsumption = UserDefaults.standard.bool(forKey: "showGrossConsumption")
        
        overviewDataRange = UserDefaults.standard.string(forKey: "overviewDataRange")
            .flatMap { OverviewDataRange(rawValue: $0) } ?? .twentyFourHours
        
        appTheme = UserDefaults.standard.string(forKey: "appTheme")
            .flatMap { AppTheme(rawValue: $0) } ?? .device
        
        userOverrodeUnits = UserDefaults.standard.bool(forKey: "userOverrodeUnits")
        
        // Save defaults if they didn't exist
        if UserDefaults.standard.string(forKey: "distanceUnit") == nil {
            UserDefaults.standard.set(distanceUnit.rawValue, forKey: "distanceUnit")
        }
        if UserDefaults.standard.string(forKey: "temperatureUnit") == nil {
            UserDefaults.standard.set(temperatureUnit.rawValue, forKey: "temperatureUnit")
        }
        if UserDefaults.standard.string(forKey: "overviewDataRange") == nil {
            UserDefaults.standard.set(overviewDataRange.rawValue, forKey: "overviewDataRange")
        }
        if UserDefaults.standard.string(forKey: "appTheme") == nil {
            UserDefaults.standard.set(appTheme.rawValue, forKey: "appTheme")
        }
        if UserDefaults.standard.object(forKey: "userOverrodeUnits") == nil {
            UserDefaults.standard.set(false, forKey: "userOverrodeUnits")
        }
        isApplyingDefaults = false
    }
    
    // MARK: - Region Detection (no location services)
    
    static func detectDistanceUnitFromRegion() -> DistanceUnit {
        // Force Imperial/Miles as requested
        return .miles
    }
    
    static func detectTemperatureUnitFromRegion() -> TemperatureUnit {
        let regionCode = Locale.current.region?.identifier ?? "US"

        // Only US commonly uses Fahrenheit
        return regionCode == "US" ? .fahrenheit : .celsius
    }

    // MARK: - Remote defaults

    func apply(globalSettings: GlobalSettings) {
        isApplyingDefaults = true

        if !userOverrodeUnits,
           let serverDistance = DistanceUnit(rawValue: globalSettings.unitOfLength.lowercased()) {
            distanceUnit = serverDistance
        }

        if let serverTemperature = TemperatureUnit(rawValue: globalSettings.unitOfTemperature.uppercased()) {
            temperatureUnit = serverTemperature
        }

        isApplyingDefaults = false
    }
    
    // MARK: - Conversion Helpers
    
    func formatDistance(_ km: Double) -> String {
        let value: Double
        let longUnit: String
        let shortUnit: String
        
        switch distanceUnit {
        case .kilometers:
            value = km
            longUnit = "km"
            shortUnit = "km"
        case .miles:
            value = km * 0.621371
            longUnit = String(localized: "Miles", locale: AppLocalization.locale) // User requested "miles" written out for k format? Or general? "16.0k miles"
            shortUnit = "mi"
        }
        
        if value >= 1000 {
            // e.g. 16.0k miles
            return String(format: "%.1fk %@", locale: AppLocalization.locale, value / 1000.0, longUnit)
        } else {
            // e.g. 150.5 mi
            return String(format: "%.1f %@", locale: AppLocalization.locale, value, shortUnit)
        }
    }
    
    func formatSpeed(_ kph: Double) -> String {
        switch distanceUnit {
        case .kilometers:
            return String(format: "%.0f km/h", locale: AppLocalization.locale, kph)
        case .miles:
            let mph = kph * 0.621371
            return String(format: "%.0f mph", locale: AppLocalization.locale, mph)
        }
    }
    
    func formatEfficiency(_ whPerKm: Double) -> String {
        switch distanceUnit {
        case .kilometers:
            return String(format: "%.0f Wh/km", locale: AppLocalization.locale, whPerKm)
        case .miles:
            let whPerMi = whPerKm * 1.60934
            return String(format: "%.0f Wh/mi", locale: AppLocalization.locale, whPerMi)
        }
    }
    
    func formatTemperature(_ celsius: Double) -> String {
        switch temperatureUnit {
        case .celsius:
            return String(format: "%.0f°C", locale: AppLocalization.locale, celsius)
        case .fahrenheit:
            let fahrenheit = (celsius * 9/5) + 32
            return String(format: "%.0f°F", locale: AppLocalization.locale, fahrenheit)
        }
    }
    
    func formatEnergy(_ kwh: Double) -> String {
        if kwh >= 1000 {
            // e.g. 1.22 MWh
            return String(format: "%.2f MWh", locale: AppLocalization.locale, kwh / 1000.0)
        } else {
            return String(format: "%.1f kWh", locale: AppLocalization.locale, kwh)
        }
    }
    
    func formatDuration(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let hours = minutes / 60
        let days = hours / 24
        let localizedNumber = self.localizedNumber

        if days >= 1 {
            let remainingHours = hours % 24
            if remainingHours > 0 {
                return "\(localizedNumber(days))d \(localizedNumber(remainingHours))h"
            }
            return "\(localizedNumber(days))d"
        } else if hours >= 1 {
            let remainingMinutes = minutes % 60
            if remainingMinutes > 0 {
                return "\(localizedNumber(hours))h \(localizedNumber(remainingMinutes))m"
            }
            return "\(localizedNumber(hours))h"
        } else {
            return "\(localizedNumber(minutes))m"
        }
    }

    private func localizedNumber(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = AppLocalization.locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
    
    func convertDistance(_ km: Double) -> Double {
        switch distanceUnit {
        case .kilometers:
            return km
        case .miles:
            return km * 0.621371
        }
    }
    
    // MARK: - Regional defaults
    
    func applyRegionDefaultsIfNeeded() {
        guard !userOverrodeUnits else { return }
        isApplyingDefaults = true
        distanceUnit = UnitsPreference.detectDistanceUnitFromRegion()
        temperatureUnit = UnitsPreference.detectTemperatureUnitFromRegion()
        isApplyingDefaults = false
    }

    func resetToDefaults() {
        isApplyingDefaults = true
        userOverrodeUnits = false
        distanceUnit = UnitsPreference.detectDistanceUnitFromRegion()
        temperatureUnit = UnitsPreference.detectTemperatureUnitFromRegion()
        showGrossConsumption = false
        overviewDataRange = .twentyFourHours
        appTheme = .device
        isApplyingDefaults = false
    }
}
