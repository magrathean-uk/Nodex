import SwiftUI

// MARK: - Spacing — 4pt grid

enum AppSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32

    static let screenPadding: CGFloat = l        // 16
    static let sectionSpacing: CGFloat = xl      // 20
    static let contentSpacing: CGFloat = m       // 12
    static let compactSpacing: CGFloat = s       // 8
    static let cardPadding: CGFloat = l          // 16
    static let interCardSpacing: CGFloat = m     // 12
    static let rowVerticalPadding: CGFloat = m   // 12
    static let rowHorizontalPadding: CGFloat = l // 16
}

enum AppCornerRadius {
    static let small: CGFloat = 10
    static let compactCard: CGFloat = 14
    static let card: CGFloat = 18
    static let control: CGFloat = 14
    static let button: CGFloat = 14
    static let pill: CGFloat = 999
    static let sheet: CGFloat = 24
    static let chartBar: CGFloat = 5
}

enum AppLayout {
    static let pagePadding: CGFloat = 16
    static let topPadding: CGFloat = 12
    static let buttonHeight: CGFloat = 50
    static let tabBarMinHeight: CGFloat = 64
    static let ctaHorizontalPadding: CGFloat = 16
    static let ctaVerticalPadding: CGFloat = 8
    static let contentMaxWidth: CGFloat = 560
    static let heroMaxWidth: CGFloat = 640
    static let rowMinHeight: CGFloat = 56
    static let bottomContentInset: CGFloat = 32
    static let metricTileMinHeight: CGFloat = 92
}

enum AppTypography {
    // Page-level hierarchy
    static let heroTitle: Font = .system(.title, design: .rounded, weight: .bold)
    static let pageTitle: Font = .title2.weight(.bold)
    static let sectionTitle: Font = .subheadline.weight(.semibold)
    static let eyebrow: Font = .system(size: 11, weight: .semibold)

    // Row-level hierarchy (two-tier)
    static let title: Font = .subheadline.weight(.semibold)
    static let body: Font = .footnote
    static let captionStrong: Font = .caption.weight(.semibold)
    static let captionWeak: Font = .caption2.weight(.medium)

    // Metrics + code
    static let metric: Font = .system(.title3, design: .rounded, weight: .bold).monospacedDigit()
    static let metricHero: Font = .system(.title, design: .rounded, weight: .bold).monospacedDigit()
    static let metricCompact: Font = .system(.headline, design: .rounded, weight: .semibold).monospacedDigit()
    static let code: Font = .footnote.monospaced()
    static let codeStrong: Font = .footnote.weight(.semibold).monospaced()
}

enum AppTracking {
    static let tightTitle: CGFloat = -0.6
    static let tightSection: CGFloat = -0.25
    static let body: CGFloat = -0.05
    static let eyebrow: CGFloat = 0.8
}

struct DS {
    // MARK: - Background / Surface
    static let appBackground        = Color("AppBackground")
    static let backgroundStart      = Color("AppBackgroundStart")
    static let backgroundEnd        = Color("AppBackgroundEnd")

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
    static let success              = Color("Success")
    static let warning              = Color("Warning")
    static let destructive          = Color("Danger")
    static let info                 = Color("AccentPrimary")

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
    static let sectionFont          = AppTypography.title
    static let eyebrowFont          = AppTypography.eyebrow
    static let rowTitleFont         = AppTypography.title
    static let rowSubtitleFont      = AppTypography.body
    static let metricValueFont      = AppTypography.metric
    static let metricLabelFont      = AppTypography.body
    static let metricCompactFont    = AppTypography.metricCompact
    static let chipFont             = AppTypography.body
    static let heroMetricFont       = AppTypography.metricHero
    static let captionFont          = AppTypography.captionStrong
    static let captionWeakFont      = AppTypography.captionWeak
    static let codeFont             = AppTypography.code
    static let codeEmphasisFont     = AppTypography.codeStrong
    static let monoFont             = Font.system(.footnote, design: .monospaced).monospacedDigit()
    static let inputFont            = AppTypography.title

    // MARK: - Spacing
    static let xxs: CGFloat                 = AppSpacing.xxs
    static let xs: CGFloat                  = AppSpacing.xs
    static let s: CGFloat                   = AppSpacing.s
    static let m: CGFloat                   = AppSpacing.m
    static let l: CGFloat                   = AppSpacing.l
    static let xl: CGFloat                  = AppSpacing.xl
    static let xxl: CGFloat                 = AppSpacing.xxl
    static let xxxl: CGFloat                = AppSpacing.xxxl

    static let screenPadding: CGFloat       = AppSpacing.screenPadding
    static let cardPadding: CGFloat         = AppSpacing.cardPadding
    static let rowVerticalPadding: CGFloat  = AppSpacing.rowVerticalPadding
    static let rowHorizontalPadding: CGFloat = AppSpacing.rowHorizontalPadding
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
    static let cardRadiusSmall: CGFloat     = AppCornerRadius.compactCard
    static let buttonRadius: CGFloat        = AppCornerRadius.button
    static let controlRadius: CGFloat       = AppCornerRadius.control
    static let chipRadius: CGFloat          = AppCornerRadius.pill
    static let segmentedRadius: CGFloat     = AppCornerRadius.control
    static let tabPillRadius: CGFloat       = AppCornerRadius.button
    static let sheetRadius: CGFloat         = AppCornerRadius.sheet

    // MARK: - Icon sizing
    static let leadingIconSize: CGFloat     = 17
    static let trailingIconSize: CGFloat    = 13
    static let iconChipSize: CGFloat        = 36

    // MARK: - Shadow / Glow
    static let cardShadowDark               = Color.black.opacity(0.32)
    static let cardShadowLight              = Color.black.opacity(0.06)
    static let glowAccent                   = Color("AccentPrimary").opacity(0.18)
    static let glowSuccess                  = Color("Success").opacity(0.22)
    static let glowDanger                   = Color("Danger").opacity(0.22)

    // MARK: - Glass
    static var glassBackground: some ShapeStyle { .ultraThinMaterial }
    static let glassFill                    = Color.white.opacity(0.06)
    static let glassStroke                  = Color.white.opacity(0.12)
    static let glassStrokeStrong            = Color.white.opacity(0.18)

    // MARK: - Animation Primitives
    static let springSnappy      = Animation.spring(response: 0.35, dampingFraction: 0.82)
    static let springResponsive  = Animation.spring(response: 0.45, dampingFraction: 0.88)
    static let springBouncy      = Animation.spring(response: 0.40, dampingFraction: 0.70)
    static let pressFeedback     = Animation.easeInOut(duration: 0.15)
    static let valueChange       = Animation.snappy(duration: 0.25)
    static let contentReveal     = Animation.snappy(duration: 0.35)
    static let microFade         = Animation.easeInOut(duration: 0.18)
}
