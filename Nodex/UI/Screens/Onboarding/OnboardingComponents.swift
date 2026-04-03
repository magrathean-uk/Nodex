import SwiftUI

// MARK: - Onboarding Container

struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?
    let contentPadding: EdgeInsets
    let ignoreKeyboard: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        progress: (current: Int, total: Int)? = nil,
        contentPadding: EdgeInsets = EdgeInsets(
            top: 0,
            leading: DS.screenPadding,
            bottom: DS.sectionSpacing,
            trailing: DS.screenPadding
        ),
        ignoreKeyboard: Bool = false,
        @ViewBuilder content: () -> Content,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.contentPadding = contentPadding
        self.ignoreKeyboard = ignoreKeyboard
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        Group {
            if ignoreKeyboard {
                AppShell(
                    content: {
                        contentStack
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    },
                    footer: {
                        OnboardingPinnedCTA {
                            bottomBar
                        }
                    }
                )
                .ignoresSafeArea(.keyboard)
            } else {
                AppShell(
                    content: {
                        contentStack
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    },
                    footer: {
                        OnboardingPinnedCTA {
                            bottomBar
                        }
                    }
                )
            }
        }
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingHeader(
                title: title,
                subtitle: subtitle,
                progress: progress
            )
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 14)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
        }
        .safeAreaPadding(.top, 10)
    }
}

// MARK: - Onboarding Header

struct OnboardingHeader: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .staggeredReveal(index: 0, trigger: title)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .staggeredReveal(index: 1, trigger: title)
            }
        }
        .padding(.bottom, 8)
    }
}

// MARK: - Onboarding Pinned CTA

struct OnboardingPinnedCTA<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.screenPadding)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(DS.backgroundEnd)
    }
}

// MARK: - Onboarding Bottom Bar

struct OnboardingBottomBar: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var isLoading: Bool = false
    var loadingTitle: String? = nil
    let onPrimary: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        Button(action: onPrimary) {
            ZStack {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(0.9)
                        Text(loadingTitle ?? primaryTitle)
                    }
                    .transition(.opacity.combined(with: .scale))
                } else {
                    Text(primaryTitle)
                        .transition(.opacity.combined(with: .scale))
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(OnboardingPrimaryButtonStyle())
        .disabled(primaryDisabled)
        .simultaneousGesture(
            TapGesture().onEnded {
                guard !primaryDisabled else { return }
                viewModel.triggerHaptic(.light)
            }
        )
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isLoading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)
    }
}

// MARK: - Button Styles

struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> some ShapeStyle {
        if !isEnabled {
            return AnyShapeStyle(DS.accent.opacity(0.4))
        }
        return AnyShapeStyle(DS.accent.opacity(isPressed ? 0.85 : 1.0))
    }
}

struct OnboardingSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let fill: AnyShapeStyle = colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.94))
            : AnyShapeStyle(.regularMaterial)

        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(DS.accentSoft.opacity(colorScheme == .dark ? 0.04 : 0.02))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.5)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private var borderColor: Color {
        colorScheme == .dark ? DS.strokeStrong : Color.black.opacity(0.08)
    }
}

// MARK: - Field Group & Labeled Field

struct OnboardingFieldGroup<Content: View>: View {
    let title: String
    let compact: Bool
    @ViewBuilder let content: Content

    init(title: String, compact: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.compact = compact
        self.content = content()
    }

    var body: some View {
        let innerSpacing: CGFloat = compact ? 6 : 12
        let padding: CGFloat = compact ? 10 : 14

        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

            VStack(alignment: .leading, spacing: innerSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(padding: padding)
        }
    }
}

struct OnboardingLabeledField<Field: View>: View {
    let label: String
    let hint: String?
    let compact: Bool
    let field: Field
    @Environment(\.colorScheme) private var colorScheme

    init(label: String, hint: String? = nil, compact: Bool = false, @ViewBuilder field: () -> Field)
    {
        self.label = label
        self.hint = hint
        self.compact = compact
        self.field = field()
    }

    var body: some View {
        let spacing: CGFloat = compact ? 3 : 6
        let fieldPadding: CGFloat = compact ? 6 : 10

        return VStack(alignment: .leading, spacing: spacing) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textPrimary)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(DS.textSecondary)
            }
            field
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(DS.textPrimary)
                .padding(fieldPadding)
                .background(
                    fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(fieldBorder, lineWidth: 1)
                )
        }
    }

    private var fieldBackground: AnyShapeStyle {
        colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.96))
            : AnyShapeStyle(.thinMaterial)
    }

    private var fieldBorder: Color {
        colorScheme == .dark ? DS.strokeStrong : Color.black.opacity(0.12)
    }
}

// MARK: - Inline Notice

struct OnboardingInlineNotice: View {
    enum Kind { case error, success, info }
    let text: String
    let kind: Kind
    var isVerbatim: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
            if isVerbatim {
                Text(verbatim: text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .foregroundStyle(foregroundColor)
        .padding(12)
        .background(
            backgroundColor.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var iconName: String {
        switch kind {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.accent
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.accent
        }
    }
}

// MARK: - InputField

struct InputField<F: View>: View {
    let label: String
    var isFocused: Bool = false
    @ViewBuilder let field: () -> F

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

            field()
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .frame(height: 52)
                .padding(.horizontal, 14)
                .background(
                    DS.surfaceSecondary,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            isFocused ? DS.accentPrimary.opacity(0.6) : DS.strokeSubtle,
                            lineWidth: 1
                        )
                )
        }
    }
}
