import SwiftUI
import UIKit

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

struct NoAutofillSecureField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var textAlignment: NSTextAlignment = .left
    var textColor: UIColor? = UIColor.label
    var font: UIFont? = UIFont.preferredFont(forTextStyle: .body)
    var returnKeyType: UIReturnKeyType = .done
    var onCommit: (() -> Void)? = nil

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = true
        field.textContentType = .oneTimeCode
        field.passwordRules = nil
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = returnKeyType
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged), for: .editingChanged)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize {
        let height: CGFloat = 44
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        uiView.textAlignment = textAlignment
        if let textColor {
            uiView.textColor = textColor
        }
        if let font {
            uiView.font = font
        }
        if !placeholder.isEmpty {
            uiView.attributedPlaceholder = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            )
        }
        uiView.returnKeyType = returnKeyType
        uiView.textContentType = .oneTimeCode
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        @Binding var text: String
        let onCommit: (() -> Void)?

        init(text: Binding<String>, onCommit: (() -> Void)?) {
            _text = text
            self.onCommit = onCommit
        }

        @objc func textChanged(_ sender: UITextField) {
            text = sender.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            onCommit?()
            textField.resignFirstResponder()
            return true
        }
    }
}

struct NoAutofillTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var textAlignment: NSTextAlignment = .left
    var textColor: UIColor? = UIColor.label
    var font: UIFont? = UIFont.preferredFont(forTextStyle: .body)
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .done
    var onCommit: (() -> Void)? = nil

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = false
        field.textContentType = .oneTimeCode
        field.passwordRules = nil
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.keyboardType = keyboardType
        field.returnKeyType = returnKeyType
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged), for: .editingChanged)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize {
        let height: CGFloat = 44
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        uiView.textAlignment = textAlignment
        if let textColor {
            uiView.textColor = textColor
        }
        if let font {
            uiView.font = font
        }
        if !placeholder.isEmpty {
            uiView.attributedPlaceholder = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            )
        }
        uiView.keyboardType = keyboardType
        uiView.returnKeyType = returnKeyType
        uiView.textContentType = .oneTimeCode
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        @Binding var text: String
        let onCommit: (() -> Void)?

        init(text: Binding<String>, onCommit: (() -> Void)?) {
            _text = text
            self.onCommit = onCommit
        }

        @objc func textChanged(_ sender: UITextField) {
            text = sender.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            onCommit?()
            textField.resignFirstResponder()
            return true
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
