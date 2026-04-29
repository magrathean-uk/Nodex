import Foundation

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
        PremiumGatePolicy.evaluate(
            feature,
            status: status,
            isDemoMode: isDemoMode,
            isDevUnlocked: isDevUnlocked
        ).isUnlocked
    }
}

public enum PremiumPaywallAction: Equatable, Sendable {
    case presentPaywall(feature: PremiumFeature)
}

public struct PremiumGateResult: Equatable, Sendable {
    public let feature: PremiumFeature
    public let isUnlocked: Bool
    public let paywallAction: PremiumPaywallAction?

    public init(feature: PremiumFeature, isUnlocked: Bool, paywallAction: PremiumPaywallAction?) {
        self.feature = feature
        self.isUnlocked = isUnlocked
        self.paywallAction = paywallAction
    }
}

public enum PremiumGatePolicy {
    public static func evaluate(
        _ feature: PremiumFeature,
        status: PremiumAccessStatus,
        isDemoMode: Bool,
        isDevUnlocked: Bool
    ) -> PremiumGateResult {
        let isUnlocked: Bool
        if isDemoMode || isDevUnlocked {
            isUnlocked = true
        } else {
            switch status {
            case .active, .trial:
                isUnlocked = true
            case .unknown, .inactive:
                isUnlocked = false
            }
        }

        return PremiumGateResult(
            feature: feature,
            isUnlocked: isUnlocked,
            paywallAction: isUnlocked ? nil : .presentPaywall(feature: feature)
        )
    }
}

public enum SubscriptionGateStatus: Equatable, Sendable {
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
        false
    }
}

public enum SubscriptionProductIDParser {
    public static func parse(_ raw: String) -> [String] {
        raw
            .split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
