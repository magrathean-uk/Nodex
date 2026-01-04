import Foundation
import SwiftData

final class DataExportService {
    private let persistence: PersistenceController

    init(persistence: PersistenceController) {
        self.persistence = persistence
    }

    enum ExportError: LocalizedError {
        case noData

        var errorDescription: String? {
            switch self {
            case .noData:
                return String(localized: "No data available to export.", locale: AppLocalization.locale)
            }
        }
    }

    func exportDrivesCSV() async throws -> URL {
        let context = persistence.newBackgroundContext()
        let descriptor = FetchDescriptor<DriveEntity>(sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        let drives = try context.fetch(descriptor)
        guard !drives.isEmpty else { throw ExportError.noData }

        var rows: [String] = [
            "id,start_date,end_date,distance_km,duration_seconds,energy_used_kwh"
        ]
        for drive in drives {
            rows.append([
                String(drive.id),
                drive.startDate.iso8601String,
                drive.endDate.iso8601String,
                String(format: "%.2f", drive.distanceKm),
                String(format: "%.0f", drive.durationSeconds),
                drive.energyUsedKWh.map { String(format: "%.2f", $0) } ?? ""
            ].joined(separator: ","))
        }
        return try writeCSV(rows, filename: "drives.csv")
    }

    func exportChargesCSV() async throws -> URL {
        let context = persistence.newBackgroundContext()
        let descriptor = FetchDescriptor<ChargeSessionEntity>(sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        let charges = try context.fetch(descriptor)
        guard !charges.isEmpty else { throw ExportError.noData }

        var rows: [String] = [
            "id,start_date,end_date,energy_added_kwh,is_dc"
        ]
        for charge in charges {
            rows.append([
                String(charge.id),
                charge.startDate.iso8601String,
                charge.endDate.iso8601String,
                String(format: "%.2f", charge.energyAddedKWh),
                charge.isDC ? "true" : "false"
            ].joined(separator: ","))
        }
        return try writeCSV(rows, filename: "charges.csv")
    }

    private func writeCSV(_ rows: [String], filename: String) throws -> URL {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try rows.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}

private extension Date {
    var iso8601String: String {
        ISO8601DateFormatter().string(from: self)
    }
}
