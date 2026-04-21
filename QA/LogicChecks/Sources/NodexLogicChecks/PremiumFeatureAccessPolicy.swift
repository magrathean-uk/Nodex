public enum PremiumFeature: Equatable, Sendable {
    case dockerOverview
    case dockerActions
    case serviceActions
    case historyExport
}

public enum PremiumAccessStatus: Equatable, Sendable {
    case unknown
    case active
    case trial
    case inactive
}

public enum PremiumFeatureAccessPolicy {
    public static func isUnlocked(
        _ feature: PremiumFeature,
        status: PremiumAccessStatus,
        isDemoMode: Bool,
        isDevUnlocked: Bool
    ) -> Bool {
        if isDemoMode || isDevUnlocked {
            return true
        }

        switch status {
        case .active, .trial:
            return true
        case .unknown, .inactive:
            return false
        }
    }
}
