import SwiftUI

#if os(iOS)
extension View {
    func navigationTitleDisplayMode(_ mode: NavigationBarItem.TitleDisplayMode) -> some View {
        self.navigationBarTitleDisplayMode(mode)
    }
}
#else
enum TitleDisplayMode {
    case inline, large, automatic
}
extension View {
    func navigationTitleDisplayMode(_ mode: TitleDisplayMode) -> some View {
        self
    }
}
#endif


// MARK: - Components

struct AppBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [DS.backgroundStart, DS.appBackground, DS.backgroundEnd],
                startPoint: .top,
                endPoint: .bottom
            )

            // Ambient accent glow — subtle in light, more present in dark
            Circle()
                .fill(DS.accentPrimary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                .frame(width: 320, height: 320)
                .blur(radius: 80)
                .offset(x: -120, y: -240)

            Circle()
                .fill(DS.accentPrimary.opacity(colorScheme == .dark ? 0.05 : 0.03))
                .frame(width: 280, height: 280)
                .blur(radius: 70)
                .offset(x: 160, y: 320)
        }
        .ignoresSafeArea()
    }
}

struct AppIconView: View {
    let size: CGFloat
    let cornerRadius: CGFloat
    let shadowRadius: CGFloat
    let shadowOffset: CGSize

    init(
        size: CGFloat,
        cornerRadius: CGFloat,
        shadowRadius: CGFloat = 0,
        shadowOffset: CGSize = .zero
    ) {
        self.size = size
        self.cornerRadius = cornerRadius
        self.shadowRadius = shadowRadius
        self.shadowOffset = shadowOffset
    }

    var body: some View {
        iconContent
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.2), radius: shadowRadius, x: shadowOffset.width, y: shadowOffset.height)
    }

    @ViewBuilder
    private var iconContent: some View {
        if let cgImage = Self.appIconCGImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .scaledToFit()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DS.cardFillElevated)
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    private static let appIconCGImage: CGImage? = loadAppIconCGImage()

    /// Load the primary app icon as a CGImage from the bundle without UIKit.
    private static func loadAppIconCGImage() -> CGImage? {
        let info = Bundle.main.infoDictionary
        let fileName: String? = {
            let sources = [
                info?["CFBundleIcons"] as? [String: Any],
                info?["CFBundleIcons~ipad"] as? [String: Any]
            ]
            for icons in sources {
                guard let icons,
                      let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                      let files = primary["CFBundleIconFiles"] as? [String],
                      let name = files.last
                else { continue }
                return name
            }
            return nil
        }()
        guard let fileName,
              let url = Bundle.main.url(forResource: fileName, withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@2x", withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@3x", withExtension: "png"),
              let provider = CGDataProvider(url: url as CFURL),
              let image = CGImage(pngDataProviderSource: provider,
                                  decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent)
        else { return nil }
        return image
    }
}

// MARK: - Layout Shell

struct AppShell<Content: View, Footer: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let content: Content
    let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        content
            .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                AppBackground()
            }
            .safeAreaInset(edge: .bottom) {
                if footer is EmptyView {
                    EmptyView()
                } else {
                    footer
                        .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                        .padding(.horizontal, AppLayout.ctaHorizontalPadding)
                        .padding(.top, AppLayout.ctaVerticalPadding)
                        .padding(.bottom, 8)
                        .background {
                            Rectangle()
                                .fill(.ultraThinMaterial.opacity(0.92))
                                .overlay(alignment: .top) {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.10))
                                        .frame(height: 0.5)
                                }
                                .ignoresSafeArea()
                        }
                }
            }
    }
}

// MARK: - Scroll Offset tracking

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct HapticRefreshableModifier: ViewModifier {
    let action: () async -> Void
    @State private var impactTrigger = 0
    @State private var successTrigger = 0

    func body(content: Content) -> some View {
        content
            .refreshable {
                impactTrigger += 1
                await action()
                successTrigger += 1
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: impactTrigger)
            .sensoryFeedback(.success, trigger: successTrigger)
    }
}

extension View {
    func contentColumn(maxWidth: CGFloat = DS.contentMaxWidth) -> some View {
        Group {
            if maxWidth.isInfinite {
                self
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                self
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    func onScrollOffset(in space: String, perform: @escaping (CGFloat) -> Void) -> some View {
        self
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(
                            key: ScrollOffsetPreferenceKey.self,
                            value: geo.frame(in: .named(space)).minY)
                }
            )
            .onPreferenceChange(ScrollOffsetPreferenceKey.self, perform: perform)
    }

    func hapticRefreshable(action: @escaping () async -> Void) -> some View {
        self.modifier(HapticRefreshableModifier(action: action))
    }
}

/// A secure text field that attempts to disable password autofill.
/// Uses .oneTimeCode content type and disables autocorrection to minimize
/// password manager interference.
struct NoAutofillSecureField: View {
    @Binding var text: String
    var placeholder: String = ""
    var onCommit: (() -> Void)? = nil

    var body: some View {
        SecureField(placeholder, text: $text)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
#if os(iOS)
            .textInputAutocapitalization(.never)
#endif
            .onSubmit {
                onCommit?()
            }
    }
}

/// A plain text field that disables autofill suggestions.
/// Uses .oneTimeCode content type to prevent standard autofill popups.
struct NoAutofillTextField: View {
    @Binding var text: String
    var placeholder: String = ""
#if os(iOS)
    var keyboardType: UIKeyboardType = .default
#endif
    var onCommit: (() -> Void)? = nil

    var body: some View {
        TextField(placeholder, text: $text)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
#if os(iOS)
            .textInputAutocapitalization(.never)
#endif
#if os(iOS)
            .keyboardType(keyboardType)
#endif
            .onSubmit {
                onCommit?()
            }
    }
}

// MARK: - Toolbar Capsule

/// Reusable top-right action capsule used on monitor pages.
struct ToolbarCapsule<Buttons: View>: View {
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 0) {
            buttons
        }
        .frame(height: 36)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                .fill(DS.surfacePrimary)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                        .strokeBorder(DS.strokeSubtle, lineWidth: 1)
                )
        )
    }
}

/// A single icon button for use inside `ToolbarCapsule`.
struct ToolbarCapsuleItem: View {
    let icon: String
    let action: () -> Void
    var isActive: Bool = false

    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isActive ? DS.textPrimary : DS.textSecondary)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(isPressed ? 0.95 : 1.0)
        ._onButtonGesture(pressing: { pressing in
            withAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                isPressed = pressing
            }
        }, perform: {})
    }
}

/// Small animated pulsing dot — use alongside live-updating content.
struct LiveIndicator: View {
    @State private var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(Color.primary)
            .frame(width: 7, height: 7)
            .opacity(pulsing && !reduceMotion ? 1.0 : 0.35)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: true),
                value: pulsing
            )
            .onAppear {
                guard !reduceMotion else { return }
                pulsing = true
            }
    }
}

struct PasswordPromptSheet: View {
    let title: String
    let message: String
    let confirmTitle: String
    var confirmRole: ButtonRole? = nil
    @Binding var password: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text(title)
                        .font(DS.titleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text(message)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                }

                NoAutofillSecureField(text: $password, placeholder: "Password")
                    .frame(height: 44)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(
                        DS.cardFillElevated,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )

                HStack(spacing: 12) {
                    Button("Cancel") {
                        password = ""
                        onCancel()
                        dismiss()
                    }
                    .buttonStyle(DSSecondaryButtonStyle())

                    Button(confirmTitle, role: confirmRole) {
                        let current = password
                        password = ""
                        onConfirm(current)
                        dismiss()
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(DS.screenPadding)
            .background(DS.cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(DS.screenPadding)
        }
    }
}
