public enum PaywallPresentationPolicy {
    public static func prefersScrollableLayout(
        availableHeight: Double,
        isAccessibilitySize: Bool
    ) -> Bool {
        isAccessibilitySize || availableHeight < 760
    }

    public static func usesTightSpacing(
        availableHeight: Double,
        isAccessibilitySize: Bool
    ) -> Bool {
        isAccessibilitySize || availableHeight < 860
    }

    public static func showsDemoAction(
        hasDemoHandler: Bool,
        isAccessGate: Bool
    ) -> Bool {
        hasDemoHandler && !isAccessGate
    }

    public static func stacksSecondaryActions(
        availableWidth: Double,
        isAccessibilitySize: Bool
    ) -> Bool {
        isAccessibilitySize || availableWidth < 405
    }

    public static func contentColumnWidth(
        availableWidth: Double,
        horizontalInset: Double,
        maxRegularWidth: Double?
    ) -> Double {
        let cappedWidth = min(maxRegularWidth ?? .greatestFiniteMagnitude, availableWidth)
        return max(0, cappedWidth - (horizontalInset * 2))
    }

    public static func compactHorizontalNudge(
        availableWidth: Double,
        isRegularWidth: Bool
    ) -> Double {
        guard !isRegularWidth, availableWidth < 430 else { return 0 }
        return -28
    }
}
