import SwiftUI

extension Color {
    static let drivingBlue = Color(red: 0.24, green: 0.54, blue: 0.93)
    static let chargingGreen = Color(red: 0.27, green: 0.78, blue: 0.54)
    static let superchargingPurple = Color(red: 0.62, green: 0.44, blue: 0.92)
    static let parkedGray = Color(.systemGray3)
    static let acChargeBlue = Color(red: 0.27, green: 0.56, blue: 0.93)
    static let dcChargeRed = Color(red: 0.88, green: 0.36, blue: 0.34)

    static func efficiencyColor(for efficiency: Double, baseline: Double) -> Color {
        guard baseline > 0 else { return .secondary }
        let ratio = efficiency / baseline
        switch ratio {
        case ..<0.85:
            return .chargingGreen
        case ..<1.1:
            return .yellow
        default:
            return .red
        }
    }
}
