import SwiftUI

// MARK: - Colors

extension Color {
    // Teslatlas-inspired palette (raw — prefer DS.* in code)
    static let drivingBlue = Color(red: 0.239, green: 0.541, blue: 0.929)
    static let chargingGreen = Color(red: 0.204, green: 0.784, blue: 0.478)
    static let superchargingPurple = Color(red: 0.620, green: 0.440, blue: 0.920)

    // Semantic colors (legacy raw values; prefer DS.success / DS.warning / DS.destructive / DS.accentPrimary)
    static let semanticGreen = Color(hex: "34C87A")
    static let semanticYellow = Color(hex: "F5A524")
    static let semanticRed = Color(hex: "FF5A5A")
    static let semanticBlue = Color(hex: "3D8AED")

    // Card backgrounds (raw — prefer DS.surface*)
    static let cardBackgroundDark = Color(red: 0.086, green: 0.094, blue: 0.122)
    #if os(iOS)
    static let cardBackgroundLight = Color(red: 0.949, green: 0.957, blue: 0.973)
    #else
    static let cardBackgroundLight = Color.gray.opacity(0.2)
    #endif
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Glass Card Modifier

struct GlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DS.cardPadding
    var cornerRadius: CGFloat = DS.cardRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark ? DS.glassStrokeStrong : Color.black.opacity(0.06),
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: colorScheme == .dark ? DS.cardShadowDark : DS.cardShadowLight,
                radius: 14, x: 0, y: 6
            )
    }
}

struct LiquidGlassModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = DS.cardPadding
    var cornerRadius: CGFloat = DS.cardRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark ? DS.glassStrokeStrong : Color.black.opacity(0.06),
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: colorScheme == .dark ? DS.cardShadowDark : DS.cardShadowLight,
                radius: 12, x: 0, y: 5
            )
    }
}

extension View {
    func glassCard(padding: CGFloat = DS.cardPadding, cornerRadius: CGFloat = DS.cardRadius) -> some View {
        modifier(GlassModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func liquidGlass(padding: CGFloat = DS.cardPadding, cornerRadius: CGFloat = DS.cardRadius) -> some View {
        modifier(LiquidGlassModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func glassBar() -> some View {
        modifier(GlassBarModifier())
    }

    func pulseIndicator(_ isActive: Bool = true) -> some View {
        self.modifier(PulseModifier(isActive: isActive))
    }

    func bounceOnTap() -> some View {
        self.modifier(BounceOnTapModifier())
    }

    /// Slight scale-down when pressed; pairs with `.onTapGesture`.
    func pressableScale(_ isPressed: Bool, scale: CGFloat = 0.97) -> some View {
        self.scaleEffect(isPressed ? scale : 1.0)
            .animation(DS.pressFeedback, value: isPressed)
    }
}

// MARK: - Animation Modifiers

struct PulseModifier: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPulsing && isActive && !reduceMotion ? 1.15 : 1.0)
            .opacity(isPulsing && isActive && !reduceMotion ? 0.7 : 1.0)
            .animation(
                isActive && !reduceMotion ? Animation.easeInOut(duration: 1.2).repeatForever(autoreverses: true) : .default,
                value: isPulsing
            )
            .onAppear { isPulsing = true }
    }
}

struct BounceOnTapModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTapped = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isTapped ? 0.9 : 1.0)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isTapped)
            .onTapGesture {
                guard !reduceMotion else { return }
                isTapped = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    isTapped = false
                }
            }
    }
}

struct GlassBarModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial)
            .overlay(
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundColor(DS.strokeSubtle),
                alignment: .top
            )
    }
}

// MARK: - Glass Pill (for badges)

struct GlassPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DS.cardPadding

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)

        content
            .padding(padding)
            .background(
                shape
                    .fill(.ultraThinMaterial)
                    .overlay(
                        shape
                            .fill(colorScheme == .dark ? DS.surfacePrimary.opacity(0.45) : Color.white.opacity(0.30))
                    )
            )
            .overlay(
                shape
                    .strokeBorder(DS.strokeStrong, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.20 : 0.06), radius: 8, x: 0, y: 4)
    }
}

extension View {
    func glassPill(padding: CGFloat = DS.cardPadding) -> some View {
        modifier(GlassPillModifier(padding: padding))
    }
}

// MARK: - Background

// AppBackground is defined in UIHelpers.swift and provides the shared layered background.

struct BackgroundGradient: View {
    enum Style {
        case `default`
        case connected
        case alert
    }

    let style: Style
    let animated: Bool

    init(style: Style = .default, animated: Bool = false) {
        self.style = style
        self.animated = animated
    }

    var body: some View {
        AppBackground()
    }
}

extension BackgroundGradient {
    static var `default`: BackgroundGradient { BackgroundGradient(style: .default, animated: false) }
    static var animatedDefault: BackgroundGradient { BackgroundGradient(style: .default, animated: true) }
    static var connected: BackgroundGradient { BackgroundGradient(style: .connected, animated: true) }
    static var alert: BackgroundGradient { BackgroundGradient(style: .alert, animated: true) }
}

extension View {
    func appBackground(_ style: BackgroundGradient = .animatedDefault) -> some View {
        background(style.ignoresSafeArea())
    }
}

// MARK: - Buttons (legacy aliases, route through DS button styles)

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DSPrimaryButtonStyle().makeBody(configuration: configuration)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DSSecondaryButtonStyle().makeBody(configuration: configuration)
    }
}

// MARK: - Motion

struct StaggeredRevealModifier<Trigger: Hashable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    let index: Int
    let trigger: Trigger
    let baseDelay: Double
    let offsetY: CGFloat
    let blurRadius: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : offsetY)
            .blur(radius: isVisible ? 0 : blurRadius)
            .onAppear { animateIn(reset: true) }
            .onChange(of: trigger) { _, _ in animateIn(reset: true) }
    }

    private func animateIn(reset: Bool) {
        guard !reduceMotion else {
            isVisible = true
            return
        }
        if reset {
            isVisible = false
        }
        let delay = baseDelay * Double(index)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            withAnimation(animation) {
                isVisible = true
            }
        }
    }
}

extension View {
    func staggeredReveal<Trigger: Hashable>(
        index: Int,
        trigger: Trigger,
        baseDelay: Double = 0.04,
        offsetY: CGFloat = 10,
        blurRadius: CGFloat = 6,
        animation: Animation = DS.contentReveal
    ) -> some View {
        modifier(
            StaggeredRevealModifier(
                index: index,
                trigger: trigger,
                baseDelay: baseDelay,
                offsetY: offsetY,
                blurRadius: blurRadius,
                animation: animation
            )
        )
    }
}

// MARK: - Core Components

struct SurfaceCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(DS.cardPadding)
            .background(DS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .stroke(DS.strokeSubtle, lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 8, x: 0, y: 4)
    }
}

struct ServerRowCard<Content: View>: View {
    let icon: String
    let title: String
    let subtitle: String?
    let content: Content

    init(
        icon: String,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        HStack(spacing: DS.cardPadding) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(DS.accentPrimary)
                .frame(width: 44, height: 44)
                .background(
                    DS.accentPrimary.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                )

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text(title)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)

                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(DS.metricLabelFont)
                        .foregroundStyle(DS.textSecondary)
                }
            }

            Spacer()

            content

            Image(systemName: "chevron.right")
                .font(.caption2.bold())
                .foregroundStyle(DS.textTertiary)
                .padding(.leading, AppSpacing.xs + 2)
        }
        .padding(.vertical, AppSpacing.s + 2)
    }
}

struct PrimaryActionCard<Content: View>: View {
    let title: String
    let subtitle: String?
    let icon: String
    let content: Content
    var action: (() -> Void)?

    init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        action: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: { action?() }) {
            VStack(alignment: .leading, spacing: DS.cardPadding) {
                HStack {
                    Image(systemName: icon)
                        .font(.title2)
                        .foregroundStyle(DS.accentPrimary)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                    Text(title)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)

                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                }

                Spacer()

                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.cardPadding)
            .background(DS.cardFillElevated)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .stroke(DS.strokeSubtle, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
            Text(title)
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            if let subtitle = subtitle {
                Text(subtitle)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.vertical, AppSpacing.s + 2)
    }
}

struct CompactToolbarStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.metricLabelFont.weight(.medium))
            .foregroundStyle(DS.textSecondary.opacity(isEnabled ? 1 : 0.5))
            .padding(.horizontal, AppSpacing.s + 2)
            .padding(.vertical, AppSpacing.xs + 2)
            .background(
                DS.cardFill.opacity(configuration.isPressed ? 0.9 : 0.6)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }
}
