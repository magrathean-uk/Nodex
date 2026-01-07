import SwiftUI

// MARK: - Components

struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [DS.backgroundStart, DS.backgroundEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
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
            .frame(maxWidth: sizeClass == .regular ? 700 : .infinity)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, sizeClass == .regular ? 24 : 0)
            .background {
                AppBackground()
            }
            .safeAreaInset(edge: .bottom) {
                footer
                    .frame(maxWidth: sizeClass == .regular ? 700 : .infinity)
                    .padding(.horizontal, sizeClass == .regular ? 24 : 0)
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
    func onScrollOffset(in space: String, perform: @escaping (CGFloat) -> Void) -> some View {
        self
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(key: ScrollOffsetPreferenceKey.self, value: geo.frame(in: .named(space)).minY)
                }
            )
            .onPreferenceChange(ScrollOffsetPreferenceKey.self, perform: perform)
    }
    
    func hapticRefreshable(action: @escaping () async -> Void) -> some View {
        self.modifier(HapticRefreshableModifier(action: action))
    }
}

/// Centralised feature flag definitions for Nodex.
struct FeatureFlags {
    /// When `true`, the Docker user interface (tab item, navigation routes)
    /// will be presented in the application. Setting this to `false`
    /// effectively hides Docker from the UI while retaining the underlying
    /// implementation. Defaults to `false`.
    static let dockerUIEnabled: Bool = false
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
            .textInputAutocapitalization(.never)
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
    var keyboardType: UIKeyboardType = .default
    var onCommit: (() -> Void)? = nil
    
    var body: some View {
        TextField(placeholder, text: $text)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(keyboardType)
            .onSubmit {
                onCommit?()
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
                    .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
