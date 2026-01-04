import SwiftUI

// UI fixes: consistent glass cards, row hit areas, and bottom safe-area padding.

struct ScreenScaffold<Content: View>: View {
    let title: String?
    let content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [DS.backgroundStart, DS.backgroundEnd],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    if let title {
                        Text(title)
                            .font(DS.titleFont)
                            .foregroundStyle(DS.textPrimary)
                    }
                    content
                }
                .padding(.horizontal, DS.screenPadding)
                .padding(.vertical, DS.screenPadding)
            }
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: DS.bottomContentInset)
            }
        }
    }
}

struct DSSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(DS.sectionFont)
            .foregroundStyle(DS.textSecondary)
    }
}

struct Card<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)

        VStack(spacing: 0) {
            content
        }
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(DS.cardFill.opacity(0.7))
            }
        }
        .clipShape(shape)
        .overlay(shape.stroke(DS.cardBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 4)
    }
}

struct CardDivider: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 1 / displayScale)
            .padding(.leading, DS.dividerInset)
    }
}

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
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, 10)
        .background(DS.cardFillElevated)
        .clipShape(Capsule())
    }
}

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
            .background(configuration.isPressed ? DS.cardFillElevated.opacity(0.85) : DS.cardFill.opacity(0.7))
    }
}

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
        case .tagAccent: return DS.accent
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
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tint.opacity(0.18))
        .foregroundStyle(tint)
        .clipShape(Capsule())
    }
}

struct DSSegmentedControl<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .tint(DS.accent)
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, 6)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: DS.segmentedRadius))
        .padding(.bottom, 8)
    }
}

struct FancyProgressBar: View {
    enum Style: Equatable {
        case determinate(Double)
        case indeterminate
        case pingPong
    }

    let style: Style
    var height: CGFloat = 10
    var gradient: LinearGradient = LinearGradient(
        colors: [DS.accent, DS.success],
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
                    .fill(DS.divider.opacity(0.4))

                switch style {
                case .determinate(let value):
                    let clamped = min(1, max(0, value))
                    Capsule()
                        .fill(gradient)
                        .frame(width: max(2, width * clamped))
                        .shadow(color: DS.accent.opacity(0.25), radius: 6, x: 0, y: 2)
                        .animation(.snappy, value: clamped)

                case .indeterminate:
                    let barWidth = max(18, width * 0.28)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: DS.accent.opacity(0.25), radius: 6, x: 0, y: 2)

                case .pingPong:
                    let barWidth = max(30, width * 0.12)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: DS.accent.opacity(0.25), radius: 6, x: 0, y: 2)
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

struct DSPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: DS.tabPillRadius, style: .continuous))
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        let base = DS.accent
        if !isEnabled {
            return base.opacity(0.45)
        }
        return base.opacity(isPressed ? 0.85 : 1.0)
    }
}

struct DSSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .overlay(
                RoundedRectangle(cornerRadius: DS.tabPillRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.tabPillRadius, style: .continuous))
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private var borderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.08)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        let base = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.04)
        return isPressed ? base.opacity(0.7) : base
    }
}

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
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 10))
    }
}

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

struct MetricTile: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DS.metricLabelFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct EmptyStateCard: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        Card {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
                Text(title)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(DS.cardPadding)
            .frame(maxWidth: .infinity)
        }
    }
}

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
        .padding(.vertical, 10)
        .background(DS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
