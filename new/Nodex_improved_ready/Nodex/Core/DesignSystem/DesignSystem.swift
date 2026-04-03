import SwiftUI

// MARK: - Colors

extension Color {
    // Teslatlas palette
    static let drivingBlue = Color(red: 0.24, green: 0.54, blue: 0.93)
    static let chargingGreen = Color(red: 0.27, green: 0.78, blue: 0.54)
    static let superchargingPurple = Color(red: 0.62, green: 0.44, blue: 0.92)
    
    // Semantic colors
    static let semanticGreen = Color(hex: "10B981")
    static let semanticYellow = Color(hex: "F59E0B")
    static let semanticRed = Color(hex: "EF4444")
    static let semanticBlue = Color(hex: "3B82F6")
    
    // Card backgrounds (Teslatlas-style solid fill)
    static let cardBackgroundDark = Color(red: 0.038, green: 0.060, blue: 0.110)
    #if os(iOS)
    static let cardBackgroundLight = Color(red: 0.970, green: 0.976, blue: 0.988)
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
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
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

// MARK: - Spacing (removed — use DS namespace)

// MARK: - Radii (removed — use DS namespace)

// MARK: - Glass Card Modifier
struct GlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DS.cardPadding

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
        let fillOpacity: CGFloat = colorScheme == .dark ? 0.96 : 0.82
        let tintOpacity: CGFloat = colorScheme == .dark ? 0.05 : 0.02
        content
            .padding(padding)
            .background {
                if colorScheme == .dark {
                    ZStack {
                        shape.fill(DS.surfacePrimary.opacity(fillOpacity))
                        shape.fill(DS.accentSoft.opacity(tintOpacity))
                    }
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(DS.surfacePrimary.opacity(fillOpacity))
                        shape.fill(DS.accentSoft.opacity(tintOpacity))
                    }
                }
            }
            .overlay(shape.stroke(colorScheme == .dark ? DS.strokeStrong : DS.strokeSubtle, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.07), radius: 12, x: 0, y: 4)
    }
}

// iOS 26 Liquid Glass Modifier - Enhanced translucency
struct LiquidGlassModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = DS.cardPadding
    var cornerRadius: CGFloat = DS.cardRadius
    
    func body(content: Content) -> some View {
        let fill: AnyShapeStyle = colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.94))
            : AnyShapeStyle(.regularMaterial)

        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        DS.accentSoft.opacity(colorScheme == .dark ? 0.18 : 0.12),
                                        Color.white.opacity(colorScheme == .dark ? 0.03 : 0.06)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        DS.strokeStrong.opacity(colorScheme == .dark ? 0.9 : 1.0),
                                        DS.strokeSubtle.opacity(colorScheme == .dark ? 0.7 : 1.0)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.5
                            )
                    )
            }
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.15), radius: 12, x: 0, y: 6)
    }
}

extension View {
    func glassCard(padding: CGFloat = DS.cardPadding) -> some View {
        modifier(GlassModifier(padding: padding))
    }
    
    /// iOS 26 enhanced liquid glass effect with gradient borders
    func liquidGlass(padding: CGFloat = 14, cornerRadius: CGFloat = DS.cardRadius) -> some View {
        modifier(LiquidGlassModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func glassBar() -> some View {
        modifier(GlassBarModifier())
    }
    
    /// Pulsing indicator animation for live status badges
    func pulseIndicator(_ isActive: Bool = true) -> some View {
        self.modifier(PulseModifier(isActive: isActive))
    }
    
    /// Bounce on tap symbol effect
    func bounceOnTap() -> some View {
        self.modifier(BounceOnTapModifier())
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
        let fill: AnyShapeStyle = colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.94))
            : AnyShapeStyle(.ultraThinMaterial)

        content
            .background(fill)
            .overlay(
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundColor(colorScheme == .dark ? DS.strokeStrong : Color.white.opacity(0.15)),
                alignment: .top
            )
    }
}

// MARK: - Glass Pill (Teslatlas-style pills/badges)
struct GlassPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DS.cardPadding

    func body(content: Content) -> some View {
        let fill: AnyShapeStyle = colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.94))
            : AnyShapeStyle(.regularMaterial)

        content
            .padding(padding)
            .background(
                Capsule(style: .continuous)
                    .fill(fill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(colorScheme == .dark ? DS.strokeStrong : Color.white.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.06), radius: 8, x: 0, y: 4)
    }
}

extension View {
    func glassPill(padding: CGFloat = DS.cardPadding) -> some View {
        modifier(GlassPillModifier(padding: padding))
    }
}

// MARK: - Background
// AppBackground is defined in UIHelpers.swift and provides the shared layered background.

// Legacy BackgroundGradient kept for callers that still reference it;
// it now renders the shared app background instead of a separate gradient.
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

// MARK: - Surface Colors (removed — use DS namespace)

// MARK: - Typography (removed — use DS namespace)

// MARK: - Buttons
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(DS.accentPrimary.opacity(isEnabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(DS.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(DS.accentSoft.opacity(isEnabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .opacity(isEnabled ? 1 : 0.6)
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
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
        animation: Animation = .snappy(duration: 0.35)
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
            .padding(DS.screenPadding)
            .background(DS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .stroke(DS.divider, lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.1), radius: 8, x: 0, y: 4)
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
                .font(.title2)
                .foregroundStyle(DS.accent)
                .frame(width: 44, height: 44)
                .background(DS.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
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
                .foregroundStyle(DS.textSecondary)
                .padding(.leading, 6)
        }
        .padding(.vertical, 10)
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
                        .font(.title)
                        .foregroundStyle(DS.accent)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)

                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                }

                Spacer()

                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.screenPadding)
            .background(DS.cardFillElevated)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .stroke(DS.divider, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            if let subtitle = subtitle {
                Text(subtitle)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .padding(.vertical, 10)
    }
}

struct CompactToolbarStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.metricLabelFont.weight(.medium))
            .foregroundStyle(DS.accent.opacity(isEnabled ? 1 : 0.6))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                DS.cardFill.opacity(configuration.isPressed ? 0.8 : 0.6)
            )
            .clipShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Metric Components moved to Components.swift
