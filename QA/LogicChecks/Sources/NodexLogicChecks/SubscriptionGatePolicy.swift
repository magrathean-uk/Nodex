public enum SubscriptionGateStatus: Equatable {
    case unknown
    case active
    case trial
    case inactive
}

public enum SubscriptionGatePolicy {
    public static func shouldShowPaywall(
        hasCompletedOnboarding: Bool,
        hasServers: Bool,
        isDemoMode: Bool,
        isDevUnlocked: Bool,
        didResolveInitialState: Bool,
        status: SubscriptionGateStatus,
        selectedServerNeedsSetup: Bool
    ) -> Bool {
        guard hasCompletedOnboarding, hasServers else { return false }
        guard !isDemoMode, !isDevUnlocked else { return false }
        guard didResolveInitialState else { return false }
        guard !selectedServerNeedsSetup else { return false }

        switch status {
        case .inactive:
            return true
        case .unknown, .active, .trial:
            return false
        }
    }
}
