import SwiftUI

struct DS {
    // Colors
    static let backgroundStart = Color("AppBackgroundStart")
    static let backgroundEnd = Color("AppBackgroundEnd")
    static let cardFill = Color("Surface")
    static let cardFillElevated = Color("Surface2")
    static let divider = Color("Divider")
    static let textPrimary = Color("TextPrimary")
    static let textSecondary = Color("TextSecondary")
    static let textTertiary = Color("TextTertiary")
    static let cardBorder = Color.primary.opacity(0.12)
    static let accent = Color(red: 0.36, green: 0.6, blue: 1.0)
    static let success = Color(red: 0.27, green: 0.8, blue: 0.52)
    static let warning = Color(red: 0.96, green: 0.71, blue: 0.28)
    static let destructive = Color(red: 0.96, green: 0.34, blue: 0.34)

    // Typography — uses semantic TextStyles for Dynamic Type support
    static let titleFont = Font.title2.weight(.semibold)
    static let sectionFont = Font.subheadline.weight(.semibold)
    static let rowTitleFont = Font.body
    static let rowSubtitleFont = Font.footnote
    static let metricValueFont = Font.body.weight(.semibold).monospacedDigit()
    static let metricLabelFont = Font.caption
    static let chipFont = Font.caption.weight(.semibold)
    static let heroMetricFont = Font.title.weight(.semibold).monospacedDigit()
    static let codeFont = Font.footnote.monospaced()
    static let codeEmphasisFont = Font.footnote.weight(.semibold).monospaced()

    // Spacing
    static let screenPadding: CGFloat = 16
    static let cardPadding: CGFloat = 14
    static let rowVerticalPadding: CGFloat = 10
    static let rowHorizontalPadding: CGFloat = 14
    static let sectionSpacing: CGFloat = 14
    static let cardSpacing: CGFloat = 12
    static let dividerInset: CGFloat = 14
    static let rowMinHeight: CGFloat = 48
    static let bottomContentInset: CGFloat = 20

    // Radii
    static let cardRadius: CGFloat = 20
    static let chipRadius: CGFloat = 12
    static let segmentedRadius: CGFloat = 12
    static let tabPillRadius: CGFloat = 14

    // Icon sizing
    static let leadingIconSize: CGFloat = 17
    static let trailingIconSize: CGFloat = 13
}
