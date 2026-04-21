public enum SubscriptionGateStatus: Equatable, Sendable {
    case unknown
    case active
    case trial
    case inactive
}

public enum SubscriptionGatePolicy {
    /// Nodex no longer blocks core diagnostics behind a startup paywall.
    public static func shouldShowPaywall(
        hasCompletedOnboarding: Bool,
        hasServers: Bool,
        isDemoMode: Bool,
        isDevUnlocked: Bool,
        didResolveInitialState: Bool,
        status: SubscriptionGateStatus,
        selectedServerNeedsSetup: Bool
    ) -> Bool {
        false
    }
}
