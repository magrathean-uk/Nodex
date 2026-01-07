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

    // Typography
    static let titleFont = Font.system(size: 22, weight: .semibold)
    static let sectionFont = Font.system(size: 15, weight: .semibold)
    static let rowTitleFont = Font.system(size: 16, weight: .regular)
    static let rowSubtitleFont = Font.system(size: 13, weight: .regular)
    static let metricValueFont = Font.system(size: 16, weight: .semibold).monospacedDigit()
    static let metricLabelFont = Font.system(size: 12, weight: .regular)
    static let chipFont = Font.system(size: 12, weight: .semibold)
    static let heroMetricFont = Font.system(size: 28, weight: .semibold).monospacedDigit()
    static let codeFont = Font.system(size: 12, weight: .regular, design: .monospaced)
    static let codeEmphasisFont = Font.system(size: 13, weight: .semibold, design: .monospaced)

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
