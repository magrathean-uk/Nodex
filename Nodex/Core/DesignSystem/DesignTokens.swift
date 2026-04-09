import SwiftUI

enum AppSpacing {
    static let xs: CGFloat = 6
    static let s: CGFloat = 10
    static let m: CGFloat = 14
    static let l: CGFloat = 18
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32

    static let screenPadding: CGFloat = l
    static let sectionSpacing: CGFloat = xl
    static let contentSpacing: CGFloat = m
    static let compactSpacing: CGFloat = s
    static let cardPadding: CGFloat = l
    static let interCardSpacing: CGFloat = m
}

enum AppCornerRadius {
    static let card: CGFloat = 16
    static let control: CGFloat = 12
    static let button: CGFloat = 14
    static let pill: CGFloat = 999
    static let sheet: CGFloat = 24
}

enum AppLayout {
    static let pagePadding: CGFloat = 16
    static let topPadding: CGFloat = 18
    static let buttonHeight: CGFloat = 48
    static let tabBarMinHeight: CGFloat = 64
    static let ctaHorizontalPadding: CGFloat = 18
    static let ctaVerticalPadding: CGFloat = 8
    static let contentMaxWidth: CGFloat = 560
    static let heroMaxWidth: CGFloat = 640
    static let rowMinHeight: CGFloat = 60
    static let bottomContentInset: CGFloat = 36
}

enum AppTypography {
    static let heroTitle: Font = .system(.largeTitle, design: .rounded, weight: .bold)
    static let pageTitle: Font = .title2.weight(.bold)
    static let sectionTitle: Font = .subheadline.weight(.semibold)
    static let body: Font = .body
    static let secondary: Font = .footnote
    static let caption: Font = .caption
    static let chip: Font = .caption.weight(.semibold)
    static let metric: Font = .system(.title3, design: .rounded, weight: .bold).monospacedDigit()
    static let metricHero: Font = .system(.title, design: .rounded, weight: .bold).monospacedDigit()
    static let code: Font = .footnote.monospaced()
}

struct DS {
    // MARK: - Background / Surface
    static let appBackground        = Color("AppBackground")
    static let backgroundStart      = Color(red: 0.020, green: 0.040, blue: 0.088)
    static let backgroundMid        = Color(red: 0.032, green: 0.058, blue: 0.122)
    static let backgroundEnd        = Color(red: 0.016, green: 0.024, blue: 0.050)

    static let surfacePrimary       = Color("Surface")
    static let surfaceSecondary     = Color("Surface2")
    static let surfaceTertiary      = Color("Surface3")

    // Legacy aliases
    static let cardFill             = Color("Surface")
    static let cardFillElevated     = Color("Surface2")

    // MARK: - Accent
    static let accentPrimary        = Color("AccentPrimary")
    static let accent               = Color("AccentPrimary")
    static let accentSoft           = Color("AccentSoft")

    // MARK: - Status
    /// Blue-led "online/healthy" signal — intentionally blue, not green
    static let success              = Color("Success")
    static let warning              = Color("Warning")
    static let destructive          = Color("Danger")

    // MARK: - Strokes / Dividers
    static let strokeSubtle         = Color("StrokeSubtle")
    static let strokeStrong         = Color("StrokeStrong")
    // Legacy aliases
    static let divider              = Color("StrokeSubtle")
    static let cardBorder           = Color("StrokeSubtle")

    // MARK: - Text
    static let textPrimary          = Color("TextPrimary")
    static let textSecondary        = Color("TextSecondary")
    static let textTertiary         = Color("TextTertiary")

    // MARK: - Typography
    static let largeTitleFont       = AppTypography.heroTitle
    static let titleFont            = AppTypography.pageTitle
    static let sectionFont          = AppTypography.sectionTitle
    static let rowTitleFont         = AppTypography.body
    static let rowSubtitleFont      = AppTypography.secondary
    static let metricValueFont      = AppTypography.metric
    static let metricLabelFont      = AppTypography.caption
    static let chipFont             = AppTypography.chip
    static let heroMetricFont       = AppTypography.metricHero
    static let codeFont             = AppTypography.code
    static let codeEmphasisFont     = Font.footnote.weight(.semibold).monospaced()
    static let monoFont             = Font.system(.body, design: .monospaced).monospacedDigit()
    static let inputFont            = AppTypography.body

    // MARK: - Spacing
    static let screenPadding: CGFloat       = AppSpacing.screenPadding
    static let cardPadding: CGFloat         = AppSpacing.cardPadding
    static let rowVerticalPadding: CGFloat  = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let sectionSpacing: CGFloat      = AppSpacing.sectionSpacing
    static let contentSpacing: CGFloat      = AppSpacing.contentSpacing
    static let cardSpacing: CGFloat         = AppSpacing.interCardSpacing
    static let cardSpacingOuter: CGFloat    = AppSpacing.xl
    static let dividerInset: CGFloat        = 16
    static let rowMinHeight: CGFloat        = AppLayout.rowMinHeight
    static let bottomContentInset: CGFloat  = AppLayout.bottomContentInset
    static let contentMaxWidth: CGFloat     = AppLayout.contentMaxWidth
    static let heroMaxWidth: CGFloat        = AppLayout.heroMaxWidth

    // MARK: - Radii
    static let cardRadius: CGFloat          = AppCornerRadius.card
    static let cardRadiusSmall: CGFloat     = AppCornerRadius.control
    static let chipRadius: CGFloat          = AppCornerRadius.pill
    static let segmentedRadius: CGFloat     = AppCornerRadius.control
    static let tabPillRadius: CGFloat       = AppCornerRadius.button

    // MARK: - Icon sizing
    static let leadingIconSize: CGFloat     = 17
    static let trailingIconSize: CGFloat    = 13

    // MARK: - Glass
    static var glassBackground: some ShapeStyle { .ultraThinMaterial }
    static let glassFill    = Color.white.opacity(0.07)
    static let glassStroke  = Color.white.opacity(0.14)
    static let glowPrimary  = Color(white: 0.60)
    static let glowSuccess  = Color(white: 0.50)

    // MARK: - Spring Animations
    static let springSnappy      = Animation.spring(response: 0.35, dampingFraction: 0.82)
    static let springResponsive  = Animation.spring(response: 0.45, dampingFraction: 0.88)
}
