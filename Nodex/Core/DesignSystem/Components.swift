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
            VStack(alignment: .leading, spacing: 8) {
                if let eyebrow {
                    Text(eyebrow.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(DS.textTertiary)
                }

                Text(title)
                    .font(DS.largeTitleFont)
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
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.7)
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
        .background(.ultraThinMaterial, in: shape)
        .overlay(
            shape.strokeBorder(
                Color.white.opacity(colorScheme == .dark ? 0.14 : 0.60),
                lineWidth: 0.75
            )
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 18, x: 0, y: 8)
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
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DS.rowTitleFont.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
            Spacer()
            Image(systemName: statusIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, 14)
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
        let rowContent = HStack(alignment: .center, spacing: 12) {
            if let leadingIcon {
                Image(systemName: leadingIcon)
                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                    .foregroundStyle(leadingIconColor)
            }

            VStack(alignment: .leading, spacing: 4) {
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

            Spacer(minLength: 10)

            if let value {
                Text(value)
                    .font(isMonospaced ? DS.metricValueFont : DS.rowTitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.trailing)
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? DS.surfaceSecondary.opacity(0.75) : Color.clear)
            .animation(.easeInOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Chip

struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.bold())
            }
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().fill(color.opacity(0.12)))
        .foregroundStyle(color)
        .overlay(Capsule().strokeBorder(color.opacity(0.20), lineWidth: 0.75))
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
        case .statusDanger: return DS.destructive
        case .statusNeutral: return DS.textSecondary
        case .tagAccent: return DS.textSecondary
        case .tagSecondary: return DS.textSecondary
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(text)
                .font(DS.chipFont)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().fill(tint.opacity(0.14)))
        .foregroundStyle(tint)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.75))
    }
}

// MARK: - AppSegmentedControl

struct AppSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String

    @Namespace private var pillNS
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(DS.chipFont)
                        .foregroundStyle(selection == option ? Color(colorScheme == .dark ? .black : .white) : DS.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: DS.cardRadiusSmall, style: .continuous)
                                    .fill(Color.primary)
                                    .matchedGeometryEffect(id: "pill", in: pillNS)
                                    .shadow(color: Color.black.opacity(0.15), radius: 8, x: 0, y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .frame(height: 50)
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(
        title: LocalizedStringKey,
        value: String,
        subtitle: String? = nil,
        icon: String? = nil,
        accent: Color = .primary,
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)

                Text(value)
                    .font(DS.heroMetricFont)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))
                    .animation(.snappy, value: value)

                if let subtitle {
                    subtitleText(subtitle)
                        .font(DS.metricLabelFont)
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .padding(DS.cardPadding)
        .glassCard(padding: 0)
        .frame(maxWidth: .infinity)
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
        colors: [Color(white: 0.55), Color(white: 0.30)],
        startPoint: .leading,
        endPoint: .trailing
    )

    @State private var shimmerPhase: CGFloat = 0

    private var styleKey: Int {
        switch style {
        case .determinate: return 0
        case .indeterminate: return 1
        case .pingPong: return 2
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DS.surfaceSecondary.opacity(0.72))

                switch style {
                case .determinate(let value):
                    let clamped = min(1, max(0, value))
                    Capsule()
                        .fill(gradient)
                        .frame(width: max(2, width * clamped))
                        .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)
                        .animation(.snappy, value: clamped)

                case .indeterminate:
                    let barWidth = max(18, width * 0.28)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)

                case .pingPong:
                    let barWidth = max(30, width * 0.12)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)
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
            .font(.headline.weight(.semibold))
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(
                buttonColor(isPressed: configuration.isPressed),
                in: RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .shadow(color: Color.black.opacity(isEnabled ? 0.20 : 0.06), radius: 10, x: 0, y: 5)
            .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
    }

    private func buttonColor(isPressed: Bool) -> Color {
        if !isEnabled { return Color(white: 0.25) }
        return Color(white: isPressed ? 0.18 : 0.10)
    }
}

// MARK: - DSSecondaryButtonStyle

struct DSSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous))
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        DS.surfaceSecondary.opacity(isPressed ? 0.55 : 0.32)
    }
}

// MARK: - StepperControl

struct StepperControl: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let unitSuffix: String

    var body: some View {
        HStack(spacing: 10) {
            Button {
                value = max(range.lowerBound, value - step)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .disabled(value <= range.lowerBound)

            Text("\(value)\(unitSuffix)")
                .font(DS.metricValueFont)
                .foregroundStyle(DS.textSecondary)
                .frame(minWidth: 48)

            Button {
                value = min(range.upperBound, value + step)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .disabled(value >= range.upperBound)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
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
            VStack(alignment: .leading, spacing: 10) {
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
            VStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
                    .frame(width: 52, height: 52)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(title)
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.cardPadding + 2)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - SearchField

struct SearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.textPrimary)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}
