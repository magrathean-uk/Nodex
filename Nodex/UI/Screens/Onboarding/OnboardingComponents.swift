import SwiftUI

// MARK: - Onboarding Container

/// An onboarding step: the step's title and subtitle in the navigation bar over an inset grouped list, with the
/// step's actions in a bar pinned above the home indicator. The bar uses the system scroll edge effect.
struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let ignoreKeyboard: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        ignoreKeyboard: Bool = false,
        @ViewBuilder content: () -> Content,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.ignoreKeyboard = ignoreKeyboard
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        let shell = List {
            content
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            OnboardingPinnedCTA {
                bottomBar
            }
        }
        .modifier(ScreenTitleModifier(title: title.isEmpty ? nil : title, subtitle: subtitle))
        .navigationBarTitleDisplayMode(title.isEmpty ? .inline : .large)

        Group {
            if ignoreKeyboard {
                shell.ignoresSafeArea(.keyboard)
            } else {
                shell
            }
        }
    }
}

// MARK: - Onboarding Pinned CTA

struct OnboardingPinnedCTA<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack {
            content
        }
        .frame(maxWidth: DS.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppSpacing.l)
        .padding(.vertical, AppSpacing.s)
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
        VStack(spacing: AppSpacing.m) {
            Button(action: onPrimary) {
                if isLoading {
                    HStack(spacing: AppSpacing.s) {
                        ProgressView()
                        Text(loadingTitle ?? primaryTitle)
                    }
                } else {
                    Text(primaryTitle)
                }
            }
            .primaryActionButton()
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
                Button(secondaryTitle) {
                    viewModel.triggerHaptic(.light)
                    onSecondary()
                }
                .secondaryActionButton()
                .accessibilityIdentifier("onboarding.secondary")
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isLoading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)
    }
}

// MARK: - Inline Notice

/// A status line in a list row: the SF Symbol and the text in the semantic colour of its kind.
struct OnboardingInlineNotice: View {
    enum Kind { case error, success, info }
    let text: String
    let kind: Kind
    var isVerbatim: Bool = false

    var body: some View {
        Label {
            Group {
                if isVerbatim {
                    Text(verbatim: text)
                } else {
                    Text(text)
                }
            }
            .foregroundStyle(kind == .info ? DS.textPrimary : foregroundColor)
        } icon: {
            Image(systemName: iconName)
                .foregroundStyle(foregroundColor)
        }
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
}
