import SwiftUI

// MARK: - Colors

extension Color {
    static let appBackgroundStart = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "0F172A") : UIColor(hex: "F0F2F5") })
    static let appBackgroundEnd = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "1E1B4B") : UIColor(hex: "E2E8F0") })
    
    static let semanticGreen = Color(hex: "10B981")
    static let semanticYellow = Color(hex: "F59E0B")
    static let semanticRed = Color(hex: "EF4444")
    static let semanticBlue = Color(hex: "3B82F6")
    
    static let cardBackgroundDark = Color.white.opacity(0.05)
    static let cardBackgroundLight = Color.black.opacity(0.05)
    
    static let textPrimary = Color(UIColor { $0.userInterfaceStyle == .dark ? .white : .black })
    static let textSecondary = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.7) : UIColor.black.withAlphaComponent(0.7) })
    static let textTertiary = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.5) : UIColor.black.withAlphaComponent(0.5) })
}

extension UIColor {
    convenience init(hex: String) {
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
        self.init(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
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
enum Radii {
    static let s: CGFloat = 16
    static let m: CGFloat = 20
    static let l: CGFloat = 24

    static let card: CGFloat = 16
    static let button: CGFloat = 14
    static let control: CGFloat = 12
}

// MARK: - Glass
struct GlassModifier: ViewModifier {
    @Environment(\.colorScheme) var colorScheme
    var padding: CGFloat = 14 // Spacing.m
    
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radii.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radii.card, style: .continuous)
                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.1 : 0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 5)
    }
}

extension View {
    func glassCard(padding: CGFloat = 14) -> some View {
        modifier(GlassModifier(padding: padding))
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
}

// MARK: - Surface Colors
enum SurfaceColor {
    static let background = Color.appBackgroundStart
    static let surface = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.05) : UIColor.black.withAlphaComponent(0.05) })
    static let surface2 = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.08) })
    static let separator = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.1) : UIColor.black.withAlphaComponent(0.1) })
    static let textPrimary = Color.textPrimary
    static let textSecondary = Color.textSecondary
    static let accent = Color.accentColor
}

// MARK: - Typography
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
            .background(Color.accentColor.opacity(isEnabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: Radii.button, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: Radii.button, style: .continuous))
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
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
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
            .padding(Spacing.l)
            .background(SurfaceColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radii.s, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radii.s, style: .continuous)
                    .stroke(SurfaceColor.separator, lineWidth: 0.5)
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
        HStack(spacing: Spacing.m) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(SurfaceColor.accent)
                .frame(width: 44, height: 44)
                .background(SurfaceColor.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Radii.s, style: .continuous))

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(title)
                    .font(AppTypography.headline)
                    .foregroundStyle(SurfaceColor.textPrimary)

                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(AppTypography.caption)
                        .foregroundStyle(SurfaceColor.textSecondary)
                }
            }

            Spacer()

            content
            
            Image(systemName: "chevron.right")
                .font(.caption2.bold())
                .foregroundStyle(SurfaceColor.textSecondary)
                .padding(.leading, Spacing.xs)
        }
        .padding(.vertical, Spacing.s)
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
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack {
                    Image(systemName: icon)
                        .font(.title)
                        .foregroundStyle(SurfaceColor.accent)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(title)
                        .font(AppTypography.headline)
                        .foregroundStyle(SurfaceColor.textPrimary)

                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(AppTypography.body)
                            .foregroundStyle(SurfaceColor.textSecondary)
                    }
                }

                Spacer()

                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.l)
            .background(SurfaceColor.surface2)
            .clipShape(RoundedRectangle(cornerRadius: Radii.m, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radii.m, style: .continuous)
                    .stroke(SurfaceColor.separator, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .font(AppTypography.heading)
                .foregroundStyle(SurfaceColor.textPrimary)

            if let subtitle = subtitle {
                Text(subtitle)
                    .font(AppTypography.caption)
                    .foregroundStyle(SurfaceColor.textSecondary)
            }
        }
        .padding(.vertical, Spacing.s)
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

struct MetricTile: View {
    let title: String
    let icon: String
    let value: String
    let subtitle: String?
    let progress: Double?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Spacing.xs) {
                Image(systemName: icon)
                    .font(.footnote.bold())
                    .foregroundStyle(color)
                
                Text(title)
                    .font(AppTypography.caption.weight(.bold))
                    .foregroundStyle(SurfaceColor.textSecondary)
                    .lineLimit(1)
                
                Spacer(minLength: 0)
            }
            
            Spacer(minLength: 0)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(AppTypography.metricNumber)
                    .foregroundStyle(SurfaceColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText(value: Double(value.filter("0123456789.".contains)) ?? 0))

                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(AppTypography.caption)
                        .foregroundStyle(SurfaceColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            
            if let progress = progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(SurfaceColor.surface2)
                        
                        Capsule()
                            .fill(color)
                            .frame(width: max(0, min(geo.size.width * progress, geo.size.width)))
                    }
                }
                .frame(height: 4)
                .padding(.top, Spacing.s)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radii.card, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 0.5)
        )
        .aspectRatio(1.6, contentMode: .fit)
    }
}

struct CompactToolbarStyle: ButtonStyle {
    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppTypography.caption.weight(.medium))
            .foregroundStyle(SurfaceColor.accent.opacity(isEnabled ? 1 : 0.6))
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, Spacing.xs)
            .background(
                SurfaceColor.surface.opacity(configuration.isPressed ? 0.8 : 0.6)
            )
            .clipShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}
