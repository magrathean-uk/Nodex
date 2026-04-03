import SwiftUI

struct DS {
    // MARK: - Background / Surface
    static let appBackground        = Color("AppBackground")
    // Legacy gradient aliases — now both map to the flat background colour
    static let backgroundStart      = Color("AppBackground")
    static let backgroundEnd        = Color("AppBackground")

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
    static let largeTitleFont       = Font.largeTitle.weight(.bold)
    static let titleFont            = Font.title2.weight(.semibold)
    static let sectionFont          = Font.subheadline.weight(.semibold)
    static let rowTitleFont         = Font.body
    static let rowSubtitleFont      = Font.footnote
    static let metricValueFont      = Font.body.weight(.semibold).monospacedDigit()
    static let metricLabelFont      = Font.caption
    static let chipFont             = Font.caption.weight(.semibold)
    static let heroMetricFont       = Font.title.weight(.semibold).monospacedDigit()
    static let codeFont             = Font.footnote.monospaced()
    static let codeEmphasisFont     = Font.footnote.weight(.semibold).monospaced()
    static let monoFont             = Font.system(.body, design: .monospaced).monospacedDigit()
    static let inputFont            = Font.body

    // MARK: - Spacing
    static let screenPadding: CGFloat       = 20
    static let cardPadding: CGFloat         = 18
    static let rowVerticalPadding: CGFloat  = 10
    static let rowHorizontalPadding: CGFloat = 14
    static let sectionSpacing: CGFloat      = 14
    static let cardSpacing: CGFloat         = 12
    static let cardSpacingOuter: CGFloat    = 16
    static let dividerInset: CGFloat        = 14
    static let rowMinHeight: CGFloat        = 64
    static let bottomContentInset: CGFloat  = 20
    static let contentMaxWidth: CGFloat     = 560

    // MARK: - Radii
    static let cardRadius: CGFloat          = 18
    static let cardRadiusSmall: CGFloat     = 14
    static let chipRadius: CGFloat          = 12
    static let segmentedRadius: CGFloat     = 12
    static let tabPillRadius: CGFloat       = 16

    // MARK: - Icon sizing
    static let leadingIconSize: CGFloat     = 17
    static let trailingIconSize: CGFloat    = 13

    // MARK: - Glass
    static var glassBackground: some ShapeStyle { .ultraThinMaterial }
    static let glassFill    = Color(white: 1, opacity: 0.06)
    static let glassStroke  = Color(white: 1, opacity: 0.12)

    // MARK: - Spring Animations
    static let springSnappy      = Animation.spring(response: 0.35, dampingFraction: 0.82)
    static let springResponsive  = Animation.spring(response: 0.45, dampingFraction: 0.88)
}
