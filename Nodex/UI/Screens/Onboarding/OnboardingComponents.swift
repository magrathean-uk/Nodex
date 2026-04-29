import SwiftUI

// MARK: - Onboarding Container

struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?
    let scrolls: Bool
    let contentPadding: EdgeInsets
    let ignoreKeyboard: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        progress: (current: Int, total: Int)? = nil,
        scrolls: Bool = true,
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
        self.scrolls = scrolls
        self.contentPadding = contentPadding
        self.ignoreKeyboard = ignoreKeyboard
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        let shell = AppShell(
            content: {
                if scrolls {
                    ScrollView {
                        contentStack
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                } else {
                    contentStack
                }
            },
            footer: {
                OnboardingPinnedCTA {
                    bottomBar
                }
            }
        )

        Group {
            if ignoreKeyboard {
                shell.ignoresSafeArea(.keyboard)
            } else {
                shell
            }
        }
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sectionSpacing) {
            OnboardingHeader(
                title: title,
                subtitle: subtitle,
                progress: progress
            )
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, AppSpacing.s)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .safeAreaPadding(.top, AppSpacing.s)
    }
}

// MARK: - Onboarding Header

struct OnboardingHeader: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            if let progress {
                OnboardingProgressPill(current: progress.current, total: progress.total)
            }

            if !title.isEmpty {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .staggeredReveal(index: 0, trigger: title)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .staggeredReveal(index: 1, trigger: title)
            }
        }
        .padding(.bottom, AppSpacing.xs)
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
        .padding(.top, AppSpacing.s)
        .padding(.bottom, 6)
    }
}

// MARK: - Onboarding Bottom Bar

struct OnboardingBottomBar: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var isLoading: Bool = false
    var loadingTitle: String? = nil
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil
    let onPrimary: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        VStack(spacing: AppSpacing.s) {
            Button(action: onPrimary) {
                ZStack {
                    if isLoading {
                        HStack(spacing: AppSpacing.s) {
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
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.primary")
            .accessibilityLabel(primaryTitle)
            .disabled(primaryDisabled)
            .simultaneousGesture(
                TapGesture().onEnded {
                    guard !primaryDisabled else { return }
                    viewModel.triggerHaptic(.light)
                }
            )
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isLoading)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)

            if let secondaryTitle, let onSecondary {
                Button(action: {
                    viewModel.triggerHaptic(.light)
                    onSecondary()
                }) {
                    Text(secondaryTitle)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OnboardingSecondaryButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.secondary")
                .accessibilityLabel(secondaryTitle)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Button Styles

struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous))
            .opacity(isEnabled ? 1 : 0.58)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> some ShapeStyle {
        if !isEnabled {
            return AnyShapeStyle(Color(white: 0.25).opacity(0.5))
        }
        return AnyShapeStyle(Color(white: isPressed ? 0.18 : 0.10))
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
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.button, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }

    private var borderColor: Color {
        colorScheme == .dark ? DS.strokeStrong : Color.black.opacity(0.09)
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
        let innerSpacing: CGFloat = compact ? AppSpacing.s : AppSpacing.contentSpacing
        let padding: CGFloat = compact ? AppSpacing.m : AppSpacing.cardPadding

        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: title)

            VStack(alignment: .leading, spacing: innerSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(padding: padding)
        }
    }
}

struct OnboardingLabeledField<Field: View>: View {
    let label: String
    let hint: String?
    let compact: Bool
    let field: Field
    @Environment(\.colorScheme) private var colorScheme

    init(label: String, hint: String? = nil, compact: Bool = false, @ViewBuilder field: () -> Field) {
        self.label = label
        self.hint = hint
        self.compact = compact
        self.field = field()
    }

    var body: some View {
        let spacing: CGFloat = compact ? AppSpacing.xs : AppSpacing.s
        let fieldPadding: CGFloat = compact ? AppSpacing.s : AppSpacing.m

        VStack(alignment: .leading, spacing: spacing) {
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
                    fieldBackground, in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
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
        HStack(alignment: .top, spacing: AppSpacing.s) {
            Image(systemName: iconName)
                .font(.subheadline.weight(.semibold))

            Group {
                if isVerbatim {
                    Text(verbatim: text)
                } else {
                    Text(text)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .foregroundStyle(foregroundColor)
        .padding(AppSpacing.m)
        .background(
            backgroundColor.opacity(0.12),
            in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .strokeBorder(backgroundColor.opacity(0.16), lineWidth: 1)
        )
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
        case .info: return DS.textSecondary
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.textSecondary
        }
    }
}

// MARK: - InputField

struct InputField<F: View>: View {
    let label: String
    var isFocused: Bool = false
    @ViewBuilder let field: () -> F

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

            field()
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .frame(minHeight: AppLayout.buttonHeight)
                .padding(.horizontal, AppSpacing.m)
                .background(
                    DS.surfaceSecondary,
                    in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                        .stroke(
                            isFocused ? Color.primary.opacity(0.6) : DS.strokeSubtle,
                            lineWidth: 1
                        )
                )
        }
    }
}

// MARK: - Progress

private struct OnboardingProgressPill: View {
    let current: Int
    let total: Int

    private var fraction: CGFloat {
        guard total > 0 else { return 0 }
        return min(1, max(0, CGFloat(current) / CGFloat(total)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.s) {
                Text("Step \(current) of \(total)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.textSecondary)
                Spacer(minLength: 0)
            }

            GeometryReader { proxy in
                let availableWidth = proxy.size.width.isFinite ? max(0, proxy.size.width) : 0
                let fillWidth = availableWidth > 0 ? max(8, availableWidth * fraction) : 0

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(DS.strokeSubtle.opacity(0.55))

                    Capsule(style: .continuous)
                        .fill(Color.primary)
                        .frame(width: fillWidth)
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
        .background(
            RoundedRectangle(cornerRadius: AppCornerRadius.pill, style: .continuous)
                .fill(Color.primary.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.pill, style: .continuous)
                .strokeBorder(DS.strokeSubtle.opacity(0.8), lineWidth: 1)
        )
    }
}
