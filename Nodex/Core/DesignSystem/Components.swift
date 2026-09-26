import SwiftUI

// MARK: - ScreenScaffold

struct ScreenScaffold<Content: View, Accessory: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String?
    let subtitle: String?
    let eyebrow: String?
    let accessory: Accessory
    let content: Content

    init(
        title: String? = nil,
        subtitle: String? = nil,
        eyebrow: String? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.eyebrow = eyebrow
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        ZStack {
            AppBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppSpacing.xl) {
                    if let title {
                        ScreenHeroHeader(
                            title: title,
                            subtitle: subtitle,
                            eyebrow: eyebrow,
                            accessory: { accessory }
                        )
                        .padding(.bottom, AppSpacing.xs)
                    }
                    content
                }
                .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                .padding(.horizontal, DS.screenPadding)
                .padding(.top, AppLayout.topPadding)
                .padding(.bottom, DS.bottomContentInset)
            }
        }
    }
}

extension ScreenScaffold where Accessory == EmptyView {
    init(
        title: String? = nil,
        subtitle: String? = nil,
        eyebrow: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            eyebrow: eyebrow,
            accessory: { EmptyView() },
            content: content
        )
    }
}

struct ScreenHeroHeader<Accessory: View>: View {
    let title: String
    let subtitle: String?
    let eyebrow: String?
    let accessory: Accessory

    init(
        title: String,
        subtitle: String? = nil,
        eyebrow: String? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.eyebrow = eyebrow
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.l) {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                if let eyebrow {
                    Text(eyebrow.uppercased())
                        .font(DS.eyebrowFont)
                        .tracking(AppTracking.eyebrow)
                        .foregroundStyle(DS.textTertiary)
                }

                Text(title)
                    .font(DS.largeTitleFont)
                    .tracking(AppTracking.tightTitle)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle {
                    Text(subtitle)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            accessory
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - DSSectionHeader

struct DSSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(DS.eyebrowFont)
            .foregroundStyle(DS.textTertiary)
            .tracking(AppTracking.eyebrow)
            .textCase(.uppercase)
    }
}

// MARK: - Card

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)

        VStack(spacing: 0) {
            content
        }
        .background(DS.surfacePrimary, in: shape)
        .overlay(
            shape.strokeBorder(DS.strokeSubtle, lineWidth: 0.75)
        )
        .shadow(
            color: colorScheme == .dark ? DS.cardShadowDark : DS.cardShadowLight,
            radius: 14, x: 0, y: 6
        )
    }
}

// MARK: - CardDivider

struct CardDivider: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 1 / displayScale)
            .padding(.leading, DS.dividerInset)
    }
}

// MARK: - StatusCapsule

struct StatusCapsule: View {
    let title: String
    let subtitle: String
    let icon: String
    let statusIcon: String
    let statusColor: Color

    var body: some View {
        HStack(spacing: AppSpacing.m) {
            Image(systemName: icon)
                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                .foregroundStyle(statusColor)
                .frame(width: DS.iconChipSize, height: DS.iconChipSize)
                .background(
                    statusColor.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                        .strokeBorder(statusColor.opacity(0.18), lineWidth: 0.75)
                )
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text(title)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: statusIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(statusColor)
                .transition(.scale.combined(with: .opacity))
                .animation(DS.valueChange, value: statusIcon)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, AppSpacing.m)
        .glassCard(padding: 0)
    }
}

// MARK: - CardRow

struct CardRow<Accessory: View>: View {
    let title: String
    let subtitle: String?
    let value: String?
    let leadingIcon: String?
    let leadingIconColor: Color
    let accessory: Accessory
    let isMonospaced: Bool
    let action: (() -> Void)?

    init(
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        leadingIcon: String? = nil,
        leadingIconColor: Color = DS.textSecondary,
        isMonospaced: Bool = false,
        action: (() -> Void)? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.leadingIcon = leadingIcon
        self.leadingIconColor = leadingIconColor
        self.isMonospaced = isMonospaced
        self.action = action
        self.accessory = accessory()
    }

    var body: some View {
        let rowContent = HStack(alignment: .center, spacing: AppSpacing.m) {
            if let leadingIcon {
                Image(systemName: leadingIcon)
                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                    .foregroundStyle(leadingIconColor)
                    .frame(width: 22)
            }

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text(title)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: AppSpacing.s)

            if let value {
                Text(value)
                    .font(isMonospaced ? DS.metricValueFont : DS.rowTitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.trailing)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: value)
            }

            accessory
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: DS.rowMinHeight)
        .contentShape(Rectangle())

        if let action {
            Button(action: action) { rowContent }
                .buttonStyle(CardRowButtonStyle())
        } else {
            rowContent
        }
    }
}

struct CardRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? DS.surfaceSecondary.opacity(0.85) : Color.clear)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }
}

// MARK: - Chip

struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: AppSpacing.xs) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.bold())
            }
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, AppSpacing.s + 2)
        .padding(.vertical, AppSpacing.xs + 2)
        .background(
            color.opacity(0.14),
            in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
        )
        .foregroundStyle(color)
        .overlay(
            RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                .strokeBorder(color.opacity(0.22), lineWidth: 0.75)
        )
    }
}

// MARK: - DSChip

enum DSChipStyle {
    case statusSuccess
    case statusWarning
    case statusDanger
    case statusNeutral
    case tagAccent
    case tagSecondary
}

struct DSChip: View {
    let text: String
    let style: DSChipStyle
    let icon: String?

    init(text: String, style: DSChipStyle, icon: String? = nil) {
        self.text = text
        self.style = style
        self.icon = icon
    }

    private var tint: Color {
        switch style {
        case .statusSuccess: return DS.success
        case .statusWarning: return DS.warning
        case .statusDanger:  return DS.destructive
        case .statusNeutral: return DS.textSecondary
        case .tagAccent:     return DS.accentPrimary
        case .tagSecondary:  return DS.textSecondary
        }
    }

    var body: some View {
        HStack(spacing: AppSpacing.xs + 2) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(text)
                .font(DS.chipFont)
        }
        .padding(.horizontal, AppSpacing.s + 3)
        .padding(.vertical, AppSpacing.xs + 2)
        .background(
            tint.opacity(0.14),
            in: RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
        )
        .foregroundStyle(tint)
        .overlay(
            RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
        )
    }
}

// MARK: - AppSegmentedControl

struct AppSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String

    @Namespace private var pillNS
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: AppSpacing.xs) {
            ForEach(options, id: \.self) { option in
                Button {
                    let animation = reduceMotion ? nil : DS.springSnappy
                    if let animation {
                        withAnimation(animation) { selection = option }
                    } else {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(DS.chipFont)
                        .foregroundStyle(selection == option ? DS.textPrimary : DS.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                                    .fill(DS.surfaceSecondary)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                                            .strokeBorder(DS.strokeStrong, lineWidth: 0.75)
                                    )
                                    .matchedGeometryEffect(id: "pill", in: pillNS)
                                    .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(AppSpacing.xs)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                .strokeBorder(DS.strokeSubtle, lineWidth: 0.5)
        )
    }
}

// MARK: - DSSegmentedControl (legacy)

struct DSSegmentedControl<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        AppSegmentedControl(selection: $selection, options: options, label: label)
    }
}

// MARK: - MetricTile

struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let subtitle: String?
    let icon: String?
    let accent: Color
    var subtitleIsVerbatim: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    init(
        title: LocalizedStringKey,
        value: String,
        subtitle: String? = nil,
        icon: String? = nil,
        accent: Color = DS.accentPrimary,
        subtitleIsVerbatim: Bool = false
    ) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.accent = accent
        self.subtitleIsVerbatim = subtitleIsVerbatim
    }

    private func subtitleText(_ subtitle: String) -> Text {
        subtitleIsVerbatim ? Text(verbatim: subtitle) : Text(LocalizedStringKey(subtitle))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(
                        accent.opacity(colorScheme == .dark ? 0.16 : 0.10),
                        in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                    )
            }

            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(title)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(value)
                    .font(DS.metricValueFont)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))
                    .animation(DS.valueChange, value: value)

                if let subtitle {
                    subtitleText(subtitle)
                        .font(DS.metricLabelFont)
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: AppLayout.metricTileMinHeight, alignment: .topLeading)
        .padding(AppSpacing.m)
        .background(DS.surfacePrimary, in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                .strokeBorder(DS.strokeSubtle, lineWidth: 0.5)
        )
    }
}

// MARK: - FancyProgressBar

struct FancyProgressBar: View {
    enum Style: Equatable {
        case determinate(Double)
        case indeterminate
        case pingPong
    }

    let style: Style
    var height: CGFloat = 10
    var gradient: LinearGradient = LinearGradient(
        colors: [DS.accentPrimary, DS.accentPrimary.opacity(0.78)],
        startPoint: .leading,
        endPoint: .trailing
    )

    @State private var shimmerPhase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var styleKey: Int {
        switch style {
        case .determinate: return 0
        case .indeterminate: return 1
        case .pingPong: return 2
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width.isFinite ? max(0, proxy.size.width) : 0
            let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)

            ZStack(alignment: .leading) {
                shape
                    .fill(DS.surfaceSecondary.opacity(0.78))

                switch style {
                case .determinate(let value):
                    let safeValue = value.isFinite ? value : 0
                    let clamped = min(1, max(0, safeValue))
                    shape
                        .fill(gradient)
                        .frame(width: width > 0 ? max(2, width * clamped) : 0)
                        .shadow(color: DS.glowAccent, radius: 4, x: 0, y: 2)
                        .animation(DS.valueChange, value: clamped)

                case .indeterminate:
                    let barWidth = width > 0 ? max(18, width * 0.28) : 0
                    shape
                        .fill(gradient.opacity(0.92))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: DS.glowAccent, radius: 4, x: 0, y: 2)

                case .pingPong:
                    let barWidth = width > 0 ? max(30, width * 0.12) : 0
                    shape
                        .fill(gradient.opacity(0.92))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: DS.glowAccent, radius: 4, x: 0, y: 2)
                }
            }
        }
        .frame(height: height)
        .onAppear { startAnimation() }
        .onChange(of: styleKey) { _, _ in startAnimation() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progress"))
    }

    private func startAnimation() {
        guard !reduceMotion else {
            shimmerPhase = 0
            return
        }
        switch style {
        case .determinate:
            shimmerPhase = 0
        case .indeterminate:
            shimmerPhase = 0
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: false)) {
                shimmerPhase = 1
            }
        case .pingPong:
            shimmerPhase = 0
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                shimmerPhase = 1
            }
        }
    }
}

// MARK: - DSPrimaryButtonStyle

struct DSPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.rowTitleFont)
            .padding(.horizontal, DS.cardPadding)
            .frame(height: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(
                buttonFill(isPressed: configuration.isPressed),
                in: RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: DS.glowAccent.opacity(isEnabled ? 0.6 : 0), radius: 10, x: 0, y: 4)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }

    private func buttonFill(isPressed: Bool) -> some ShapeStyle {
        if !isEnabled {
            return AnyShapeStyle(DS.surfaceTertiary)
        }
        let base = DS.accentPrimary
        return AnyShapeStyle(isPressed ? base.opacity(0.82) : base)
    }
}

// MARK: - DSSecondaryButtonStyle

struct DSSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.rowTitleFont)
            .padding(.horizontal, DS.cardPadding)
            .frame(height: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .strokeBorder(DS.strokeStrong, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.6)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }
}

// MARK: - StepperControl

struct StepperControl: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let unitSuffix: String
    var accessibilityLabel: String? = nil

    var body: some View {
        HStack(spacing: AppSpacing.s) {
            Button {
                value = max(range.lowerBound, value - step)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Decrease \(adjustmentSubject)")
            .accessibilityValue("\(value)\(unitSuffix)")
            .disabled(value <= range.lowerBound)

            Text("\(value)\(unitSuffix)")
                .font(DS.metricCompactFont)
                .foregroundStyle(DS.textPrimary)
                .frame(minWidth: 52)
                .contentTransition(.numericText(value: Double(value)))
                .animation(DS.valueChange, value: value)

            Button {
                value = min(range.upperBound, value + step)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Increase \(adjustmentSubject)")
            .accessibilityValue("\(value)\(unitSuffix)")
            .disabled(value >= range.upperBound)
        }
        .padding(.horizontal, AppSpacing.s)
        .padding(.vertical, AppSpacing.xs + 2)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                .strokeBorder(DS.strokeSubtle, lineWidth: 0.5)
        )
    }

    private var adjustmentSubject: String {
        accessibilityLabel ?? (unitSuffix.isEmpty ? "value" : unitSuffix)
    }
}

// MARK: - MetricGridCard

struct MetricGridCard<Content: View>: View {
    let title: String?
    let content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                if let title {
                    Text(title)
                        .font(DS.sectionFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.cardPadding)
                        .padding(.top, DS.cardPadding)
                }
                content
                    .padding([.horizontal, .bottom], DS.cardPadding)
            }
        }
    }
}

// MARK: - EmptyStateCard

struct EmptyStateCard: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        Card {
            VStack(spacing: AppSpacing.m) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(DS.accentPrimary)
                    .frame(width: 56, height: 56)
                    .background(
                        DS.accentPrimary.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                    )
                Text(title)
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.cardPadding + AppSpacing.xs)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - DSInputField modifier

private struct DSInputFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(DS.inputFont)
            .foregroundStyle(DS.textPrimary)
            .padding(.horizontal, DS.rowHorizontalPadding)
            .frame(height: AppLayout.buttonHeight - 6)
            .background(
                DS.surfaceSecondary,
                in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                    .strokeBorder(DS.strokeSubtle, lineWidth: 1)
            )
    }
}

extension View {
    /// Apply the design system's text-input chrome to a `TextField` (or similar).
    /// Use for inline fields without a separate label; pair with `InputField` when a label is needed.
    func dsInputField() -> some View {
        modifier(DSInputFieldModifier())
    }
}

// MARK: - SearchField

struct SearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: AppSpacing.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.textPrimary)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(DS.textTertiary)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .frame(minHeight: 44)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                .strokeBorder(DS.strokeSubtle, lineWidth: 0.75)
        )
        .animation(DS.microFade, value: text.isEmpty)
    }
}
