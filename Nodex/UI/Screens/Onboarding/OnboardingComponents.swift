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
        let shell = ZStack {
            AppBackground()

            Group {
                if scrolls {
                    ScrollView {
                        contentStack
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                } else {
                    contentStack
                }
            }
        }
        .overlay(alignment: .top) {
            OnboardingTopFade()
                .allowsHitTesting(false)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            OnboardingPinnedCTA {
                bottomBar
            }
        }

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
            .padding(.top, AppSpacing.xxxl)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
        }
        .frame(maxWidth: DS.contentMaxWidth, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

// MARK: - Onboarding Header

struct OnboardingHeader: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .tracking(AppTracking.tightTitle)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .staggeredReveal(index: 0, trigger: title)
            }

            if let subtitle {
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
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
            Rectangle()
                .fill(DS.strokeSubtle.opacity(0.72))
                .frame(height: 0.5)

            VStack {
                content
            }
            .frame(maxWidth: DS.contentMaxWidth)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, AppLayout.ctaHorizontalPadding)
            .padding(.vertical, AppLayout.ctaVerticalPadding)
        }
        .frame(maxWidth: .infinity)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial.opacity(0.94))
                .overlay(DS.backgroundStart.opacity(0.58))
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [
                    Color.clear,
                    DS.backgroundStart.opacity(0.72)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: AppSpacing.xxxl)
            .offset(y: -AppSpacing.xxxl)
            .allowsHitTesting(false)
        }
    }
}

private struct OnboardingTopFade: View {
    var body: some View {
        LinearGradient(
            colors: [
                DS.backgroundStart.opacity(0.95),
                DS.backgroundStart.opacity(0.72),
                DS.backgroundStart.opacity(0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 92)
        .background(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial.opacity(0.78))
                .frame(height: 56)
        }
        .ignoresSafeArea(edges: .top)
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
        GeometryReader { proxy in
            let maxWidth = proxy.size.width > 0 ? min(proxy.size.width * 0.92, DS.contentMaxWidth) : 320

            VStack(spacing: AppSpacing.m) {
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
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(height: secondaryTitle != nil ? AppLayout.buttonHeight * 2 + AppSpacing.m : AppLayout.buttonHeight)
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
            .font(DS.rowTitleFont)
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(buttonFill(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous))
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
    }

    private func buttonFill(isPressed: Bool) -> Color {
        let base = DS.accentPrimary
        if !isEnabled {
            return base.opacity(0.45)
        }
        return base.opacity(isPressed ? 0.82 : 1.0)
    }
}

struct OnboardingSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.rowTitleFont)
            .frame(minHeight: AppLayout.buttonHeight)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.buttonRadius, style: .continuous)
                    .strokeBorder(DS.strokeStrong, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : DS.pressFeedback, value: configuration.isPressed)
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
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)

            if let hint {
                Text(hint)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }

            field
                .textFieldStyle(.plain)
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .padding(fieldPadding)
                .background(
                    fieldBackground, in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                        .stroke(DS.strokeStrong, lineWidth: 1)
                )
        }
    }

    private var fieldBackground: AnyShapeStyle {
        colorScheme == .dark
            ? AnyShapeStyle(DS.surfacePrimary.opacity(0.96))
            : AnyShapeStyle(.thinMaterial)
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
                .font(DS.rowTitleFont)

            Group {
                if isVerbatim {
                    Text(verbatim: text)
                } else {
                    Text(text)
                }
            }
            .font(DS.rowSubtitleFont)
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .foregroundStyle(foregroundColor)
        .padding(AppSpacing.m)
        .background(
            tintColor.opacity(0.14),
            in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                .strokeBorder(tintColor.opacity(0.20), lineWidth: 1)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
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
        case .info: return DS.accentPrimary
        }
    }

    private var tintColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.accentPrimary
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
                .font(DS.sectionFont)
                .foregroundStyle(DS.textSecondary)

            field()
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .frame(minHeight: AppLayout.buttonHeight)
                .padding(.horizontal, AppSpacing.m)
                .background(
                    DS.surfaceSecondary,
                    in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                        .stroke(
                            isFocused ? DS.accentPrimary : DS.strokeSubtle,
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
                .animation(DS.microFade, value: isFocused)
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
                    .font(DS.captionFont)
                    .foregroundStyle(DS.accentPrimary)
                    .tracking(AppTracking.eyebrow)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
            }

            GeometryReader { proxy in
                let availableWidth = proxy.size.width.isFinite ? max(0, proxy.size.width) : 0
                let fillWidth = availableWidth > 0 ? max(8, availableWidth * fraction) : 0
                let shape = RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)

                ZStack(alignment: .leading) {
                    shape
                        .fill(DS.strokeSubtle.opacity(0.55))

                    shape
                        .fill(
                            LinearGradient(
                                colors: [DS.accentPrimary, DS.accentPrimary.opacity(0.78)],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                        .shadow(color: DS.glowAccent, radius: 4, x: 0, y: 2)
                        .animation(DS.springSnappy, value: fillWidth)
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
        .background(
            RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                .fill(DS.accentPrimary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.chipRadius, style: .continuous)
                .strokeBorder(DS.accentPrimary.opacity(0.16), lineWidth: 1)
        )
    }
}
