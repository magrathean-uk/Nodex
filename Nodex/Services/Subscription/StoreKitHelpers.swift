import StoreKit

extension Product.SubscriptionPeriod.Unit {
    func displayName(count: Int) -> String {
        switch self {
        case .day: return count == 1 ? "day" : "days"
        case .week: return count == 1 ? "week" : "weeks"
        case .month: return count == 1 ? "month" : "months"
        case .year: return count == 1 ? "year" : "years"
        @unknown default: return "period"
        }
    }
}
