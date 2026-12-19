import NodexCore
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

/// The system grouped background behind every screen.
struct AppBackground: View {
    var body: some View {
        DS.appBackground
            .ignoresSafeArea()
    }
}

/// The app's own icon, masked to the icon shape. Falls back to an SF Symbol when the bundle icon is unavailable.
struct AppIconView: View {
    let size: CGFloat
    let cornerRadius: CGFloat

    init(size: CGFloat, cornerRadius: CGFloat) {
        self.size = size
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        if let cgImage = Self.appIconCGImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            Image(systemName: "server.rack")
                .font(.largeTitle)
                .foregroundStyle(DS.accentPrimary)
                .frame(width: size, height: size)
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

private struct OutcomeRefreshableModifier: ViewModifier {
    let action: () async -> RefreshFeedback
    @State private var trigger = 0
    @State private var outcome = RefreshFeedback.skipped

    func body(content: Content) -> some View {
        content
            .refreshable {
                outcome = await action()
                trigger += 1
            }
            .sensoryFeedback(trigger: trigger) { _, _ in outcome == .succeeded ? .success : .warning }
    }
}

extension View {
    func hapticRefreshable(action: @escaping () async -> Void) -> some View {
        self.modifier(HapticRefreshableModifier(action: action))
    }

    /// A pull to refresh whose feedback follows what the work did: success only for a new reading.
    func outcomeRefreshable(action: @escaping () async -> RefreshFeedback) -> some View {
        self.modifier(OutcomeRefreshableModifier(action: action))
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

/// A password request in a system form sheet: Cancel and the confirming action sit in the navigation bar.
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
        NavigationStack {
            Form {
                Section {
                    NoAutofillSecureField(text: $password, placeholder: "Password")
                        .frame(minHeight: 44)
                } footer: {
                    Text(message)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        password = ""
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, role: confirmRole ?? .confirm) {
                        let current = password
                        password = ""
                        onConfirm(current)
                        dismiss()
                    }
                    .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
