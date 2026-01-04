import Foundation
import SwiftData

@Model
final class VehicleProfile {
    var id: UUID
    var modelId: String
    var modelDisplay: String
    var year: Int
    var trimId: String
    var trimDisplay: String
    var driveType: String
    var estUsableKWhMin: Double?
    var estUsableKWhMax: Double?
    var userUsableKWhOverride: Double?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        modelId: String,
        modelDisplay: String,
        year: Int,
        trimId: String,
        trimDisplay: String,
        driveType: String,
        estUsableKWhMin: Double?,
        estUsableKWhMax: Double?,
        userUsableKWhOverride: Double?
    ) {
        self.id = id
        self.modelId = modelId
        self.modelDisplay = modelDisplay
        self.year = year
        self.trimId = trimId
        self.trimDisplay = trimDisplay
        self.driveType = driveType
        self.estUsableKWhMin = estUsableKWhMin
        self.estUsableKWhMax = estUsableKWhMax
        self.userUsableKWhOverride = userUsableKWhOverride
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    var estimatedUsableKWh: Double? {
        if let override = userUsableKWhOverride { return override }
        if let min = estUsableKWhMin, let max = estUsableKWhMax {
            return (min + max) / 2.0
        }
        return estUsableKWhMax ?? estUsableKWhMin
    }
}
