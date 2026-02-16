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
    static let cardBackgroundDark = Color.white.opacity(0.05)
    #if os(iOS)
    static let cardBackgroundLight = Color(.secondarySystemBackground)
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

// MARK: - Spacing
@available(*, deprecated, message: "Use DS namespace spacing values instead")
enum Spacing {
    static let xs: CGFloat = 6
    static let s: CGFloat = 10
    static let m: CGFloat = 14
    static let l: CGFloat = 18
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32

    static let screenPadding: CGFloat = l
    static let sectionSpacing: CGFloat = l
    static let contentSpacing: CGFloat = m
    static let compactSpacing: CGFloat = s
}

// MARK: - Radii
@available(*, deprecated, message: "Use DS namespace radius values instead")
enum Radii {
    static let s: CGFloat = 16
    static let m: CGFloat = 20
    static let l: CGFloat = 24

    static let card: CGFloat = 16
    static let button: CGFloat = 14
    static let control: CGFloat = 12
}

// MARK: - Glass (Teslatlas-style)
struct GlassModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = 14 // DS.cardPadding
    
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .fill(cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 10, x: 0, y: 6)
    }
    
    private var cardBackground: Color {
        colorScheme == .dark ? Color.cardBackgroundDark : Color.cardBackgroundLight
    }
}

// iOS 26 Liquid Glass Modifier - Enhanced translucency
struct LiquidGlassModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = 14
    var cornerRadius: CGFloat = DS.cardRadius
    
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.15),
                                        Color.white.opacity(colorScheme == .dark ? 0.02 : 0.05)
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
                                        Color.white.opacity(colorScheme == .dark ? 0.2 : 0.4),
                                        Color.white.opacity(colorScheme == .dark ? 0.05 : 0.1)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.5
                            )
                    )
            }
            .shadow(color: Color.black.opacity(0.15), radius: 12, x: 0, y: 6)
    }
}

extension View {
    func glassCard(padding: CGFloat = 14) -> some View {
        modifier(GlassModifier(padding: padding))
    }
    
    /// iOS 26 enhanced liquid glass effect with gradient borders
    func liquidGlass(padding: CGFloat = 14, cornerRadius: CGFloat = DS.cardRadius) -> some View {
        modifier(LiquidGlassModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func glassBar() -> some View {
        self
            .background(.ultraThinMaterial)
            .overlay(
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundColor(Color.white.opacity(0.15)),
                alignment: .top
            )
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

// MARK: - Glass Pill (Teslatlas-style pills/badges)
struct GlassPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = DS.cardPadding

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.06), radius: 8, x: 0, y: 4)
    }
}

extension View {
    func glassPill(padding: CGFloat = DS.cardPadding) -> some View {
        modifier(GlassPillModifier(padding: padding))
    }
}

// MARK: - Background Gradient (Teslatlas-style)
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
        ZStack {
            LinearGradient(
                colors: gradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if animated {
                LinearGradient(
                    colors: overlayColors,
                    startPoint: .bottomTrailing,
                    endPoint: .topLeading
                )
                .blendMode(.softLight)
                .opacity(0.6)
                .ignoresSafeArea()
            }
        }
    }

    private var gradientColors: [Color] {
        switch style {
        case .default:
            #if os(iOS)
            return [Color(.systemBackground), Color(.secondarySystemBackground)]
            #else
            return [Color.white, Color.gray.opacity(0.1)]
            #endif
        case .connected:
            #if os(iOS)
            return [Color(.systemBackground), Color.chargingGreen.opacity(0.15)]
            #else
            return [Color.white, Color.chargingGreen.opacity(0.15)]
            #endif
        case .alert:
            #if os(iOS)
            return [Color(.systemBackground), Color.semanticRed.opacity(0.15)]
            #else
            return [Color.white, Color.semanticRed.opacity(0.15)]
            #endif
        }
    }

    private var overlayColors: [Color] {
        switch style {
        case .default:
            return [Color.white.opacity(0.12), Color.black.opacity(0.06)]
        case .connected:
            return [Color.chargingGreen.opacity(0.22), Color.white.opacity(0.05)]
        case .alert:
            return [Color.semanticRed.opacity(0.22), Color.white.opacity(0.05)]
        }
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

// MARK: - Surface Colors
@available(*, deprecated, message: "Use DS namespace instead (e.g., DS.backgroundStart, DS.cardFill, DS.textPrimary)")
enum SurfaceColor {
    static let background = Color("AppBackgroundStart")
    static let surface = Color("Surface")
    static let surface2 = Color("Surface2")
    static let separator = Color("Divider")
    static let textPrimary = Color("TextPrimary")
    static let textSecondary = Color("TextSecondary")
    static let accent = Color.accentColor
}

// MARK: - Typography
@available(*, deprecated, message: "Use DS namespace instead (e.g., DS.sectionTitleFont, DS.rowTitleFont)")
enum AppTypography {
    static let largeTitle = Font.system(.title2, design: .default).weight(.bold)
    static let title = Font.system(.title3, design: .default).weight(.bold)
    static let title2 = Font.system(.headline, design: .default).weight(.semibold)
    static let title3 = Font.system(.subheadline, design: .default).weight(.semibold)
    
    static let headline = Font.system(.headline, design: .default).weight(.semibold)
    static let body = Font.system(.body, design: .default)
    static let subheadline = Font.system(.subheadline, design: .default)
    static let footnote = Font.system(.footnote, design: .default)
    static let caption = Font.system(.caption, design: .default)
    static let caption2 = Font.system(.caption2, design: .default)
    
    // Teslatlas-style rounded fonts for metrics - reduced size
    static let metricNumber = Font.system(.headline, design: .rounded).weight(.bold)
    static let metricLabel = Font.system(.caption2, design: .default).weight(.medium)
    static let code = Font.system(.caption2, design: .monospaced)

    static let heading = title3

    // Semantic aliases
    static let onboardingTitle = largeTitle
    static let onboardingSubtitle = subheadline
    static let sectionTitle = title2
}

// Aliases for compatibility
@available(*, deprecated, message: "Use DS namespace instead")
typealias AppFont = AppTypography

// MARK: - Buttons
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(DS.accent.opacity(isEnabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: DS.tabPillRadius, style: .continuous))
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
            .frame(height: 44)
            .background(DS.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.tabPillRadius, style: .continuous))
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

struct AppSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    
    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .padding(4)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil
    
    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.caption2.bold())
            }
            Text(text)
                .font(.caption.bold())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(0.3), lineWidth: 0.5)
        )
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

// MARK: - Metric Components (Teslatlas-style)

struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let subtitle: String?
    let icon: String?
    let accent: Color // Added for Nodex compatibility
    var subtitleIsVerbatim: Bool = false
    
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    
    init(title: LocalizedStringKey, value: String, subtitle: String? = nil, icon: String? = nil, accent: Color = .primary, subtitleIsVerbatim: Bool = false) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.accent = accent
        self.subtitleIsVerbatim = subtitleIsVerbatim
    }

    private var aspectRatio: CGFloat {
        horizontalSizeClass == .regular ? 1.8 : 1.7
    }

    private func subtitleText(_ subtitle: String) -> Text {
        subtitleIsVerbatim ? Text(verbatim: subtitle) : Text(LocalizedStringKey(subtitle))
    }
    
    var body: some View {
        // Compact layout for Nodex Overview
        // Reduced padding and slightly smaller fonts to fit 4 tiles comfortably
        VStack(alignment: .center, spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
            }

            Text(title)
                .font(DS.metricLabelFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold)) // Reduced from title2
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))
                .animation(.snappy, value: value)

            if let subtitle = subtitle {
                subtitleText(subtitle)
                    .font(DS.metricLabelFont)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .glassCard(padding: 10) // Reduced padding from m to s
        .frame(maxWidth: .infinity)
        // Aspect ratio removed to allow parent control (25% shorter requirement)
    }
}
