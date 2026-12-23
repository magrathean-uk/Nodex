import SwiftUI

// Nodex draws with the system: list rows, insets and shapes come from `List`, `Section` and the control styles,
// so the only spacing tokens left are the few stacks inside rows and overlays.

// MARK: - Spacing (4 pt grid)

enum AppSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20

    static let screenPadding: CGFloat = l
}

// MARK: - Typography (Dynamic Type text styles)

enum AppTypography {
    static let heroTitle: Font = .largeTitle.weight(.bold)
    static let pageTitle: Font = .title2.weight(.bold)

    static let title: Font = .body
    static let body: Font = .subheadline
    static let captionWeak: Font = .caption2.weight(.medium)

    static let metric: Font = .title3.weight(.semibold).monospacedDigit()
    static let metricCompact: Font = .headline.monospacedDigit()
    static let code: Font = .footnote.monospaced()
    static let codeStrong: Font = .footnote.weight(.semibold).monospaced()
}

// Colours are the system's semantic colours (grouped backgrounds, labels, separators and status colours) so the app
// follows Light, Dark, Increase Contrast and the current platform palette. Only the brand accent is an asset.
struct DS {
    // MARK: - Background

    static let appBackground = Color(uiColor: .systemGroupedBackground)

    // MARK: - Accent and status

    static let accentPrimary = Color("AccentPrimary")
    static let success = Color(uiColor: .systemGreen)
    static let warning = Color(uiColor: .systemOrange)
    static let destructive = Color(uiColor: .systemRed)

    // MARK: - Lines and text

    static let strokeSubtle = Color(uiColor: .separator)
    static let textPrimary = Color(uiColor: .label)
    static let textSecondary = Color(uiColor: .secondaryLabel)
    static let textTertiary = Color(uiColor: .tertiaryLabel)

    // MARK: - Typography

    static let largeTitleFont = AppTypography.heroTitle
    static let titleFont = AppTypography.pageTitle
    static let rowTitleFont = AppTypography.title
    static let rowSubtitleFont = AppTypography.body
    static let metricValueFont = AppTypography.metric
    static let metricLabelFont = AppTypography.body
    static let metricCompactFont = AppTypography.metricCompact
    static let captionWeakFont = AppTypography.captionWeak
    static let codeFont = AppTypography.code
    static let codeEmphasisFont = AppTypography.codeStrong
    static let inputFont = Font.body

    // MARK: - Layout

    /// The widest a list and the onboarding action bar get on iPad, so that a value stays near its label.
    static let contentMaxWidth: CGFloat = 700

    // MARK: - Animation

    static let springSnappy = Animation.spring(response: 0.35, dampingFraction: 0.82)
    static let springResponsive = Animation.spring(response: 0.45, dampingFraction: 0.88)
    static let springBouncy = Animation.spring(response: 0.40, dampingFraction: 0.70)
    static let valueChange = Animation.snappy(duration: 0.25)
    static let contentReveal = Animation.snappy(duration: 0.35)
    static let microFade = Animation.easeInOut(duration: 0.18)
}
