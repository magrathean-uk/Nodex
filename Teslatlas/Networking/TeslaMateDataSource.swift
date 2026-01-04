//
//  TeslaMateDataSource.swift
//  Teslatlas
//
//  Protocol defining TeslaMate data source interface

import Foundation

protocol TeslaMateDataSource: Sendable {
    func fetchGlobalSettings() async throws -> GlobalSettings
    func fetchCars() async throws -> [Car]
    func fetchStatus(for carId: Int) async throws -> CarStatus
    func fetchBatteryHealth(for carId: Int, nominalCapacity: Double) async throws -> BatteryHealth
    func fetchBatteryHealthHistory(for carId: Int, nominalCapacity: Double) async throws -> [BatteryHealth]
    func fetchDrives(for carId: Int, from: Date, to: Date, minDistanceKm: Double?) async throws -> [Drive]
    func fetchCharges(for carId: Int, from: Date, to: Date) async throws -> [ChargeSession]
    func fetchChargeSamples(for chargeProcessId: Int) async throws -> [ChargeSample]
}

enum TeslaMateError: Error, LocalizedError {
    case invalidURL
    case unauthorized
    case serverUnavailable
    case badResponse
    case decodingError(Error)
    case networkError(Error)
    case certificateValidationFailed
    case noCarsFound
    case missingData
    
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Invalid database URL", locale: AppLocalization.locale)
        case .unauthorized:
            return String(localized: "Authentication failed. Check your API token.", locale: AppLocalization.locale)
        case .serverUnavailable:
            return String(localized: "Database server is unavailable", locale: AppLocalization.locale)
        case .badResponse:
            return String(localized: "Received invalid response from server", locale: AppLocalization.locale)
        case .decodingError(let error):
            return String(
                format: String(localized: "Failed to decode response: %@", locale: AppLocalization.locale),
                error.localizedDescription
            )
        case .networkError(let error):
            return String(
                format: String(localized: "Network error: %@", locale: AppLocalization.locale),
                error.localizedDescription
            )
        case .certificateValidationFailed:
            return String(localized: "Secure connection failed. The server's certificate could not be validated.", locale: AppLocalization.locale)
        case .noCarsFound:
            return String(localized: "No cars found in the database", locale: AppLocalization.locale)
        case .missingData:
            return String(localized: "Required data missing from response", locale: AppLocalization.locale)
        }
    }
}
