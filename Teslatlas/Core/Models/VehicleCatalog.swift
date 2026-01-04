import Foundation

struct VehicleCatalog: Decodable {
    let schemaVersion: Int
    let models: [VehicleCatalogModel]
}

struct VehicleCatalogModel: Decodable {
    let id: String
    let display: String
    let yearMin: Int
    let yearMax: Int
    let yearBands: [VehicleYearBand]
}

struct VehicleYearBand: Decodable {
    let from: Int
    let to: Int
    let trims: [VehicleTrim]
}

struct VehicleTrim: Decodable, Hashable {
    let id: String
    let display: String
    let drive: String
    let estUsableKWhMin: Double?
    let estUsableKWhMax: Double?
    let notes: String?
}

final class VehicleCatalogLoader {
    static let shared = VehicleCatalogLoader()
    let catalog: VehicleCatalog

    init(bundle: Bundle = .main) {
        guard let url = bundle.url(forResource: "VehicleCatalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(VehicleCatalog.self, from: data) else {
            catalog = VehicleCatalog(schemaVersion: 1, models: [])
            return
        }
        catalog = decoded
    }

    func model(for id: String?) -> VehicleCatalogModel? {
        guard let id else { return nil }
        return catalog.models.first(where: { $0.id == id })
    }

    func years(for modelId: String?) -> [Int] {
        guard let model = model(for: modelId) else { return [] }
        var years: [Int] = []
        for band in model.yearBands {
            years.append(contentsOf: band.from...band.to)
        }
        return Array(Set(years)).sorted()
    }

    func trims(for modelId: String?, year: Int) -> [VehicleTrim] {
        guard let model = model(for: modelId) else { return [] }
        return model.yearBands
            .filter { band in
                year >= band.from && year <= band.to
            }
            .flatMap { $0.trims }
    }

    func trimDisplay(modelId: String?, trimId: String?) -> String? {
        guard let trimId else { return nil }
        return catalog.models
            .flatMap { $0.yearBands }
            .flatMap { $0.trims }
            .first(where: { $0.id == trimId })
            .map { $0.display }
    }

    func estimatedUsableKWhRange(modelId: String?, year: Int, trimId: String?) -> (Double?, Double?) {
        guard let trimId else { return (nil, nil) }
        let trims = trims(for: modelId, year: year)
        guard let trim = trims.first(where: { $0.id == trimId }) else { return (nil, nil) }
        return (trim.estUsableKWhMin, trim.estUsableKWhMax)
    }
}
