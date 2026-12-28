import ImageIO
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

/// The service, container or power action whose outcome the server has not told yet. While it is shown, the
/// screen offers no other one.
struct RunningActionRow: View {
    let running: RunningAction

    var body: some View {
        CardRow(
            title: running.statusTitle,
            subtitle: running.statusText(startTime: running.startedAt.formatted(date: .omitted, time: .shortened)),
            leadingIcon: "hourglass",
            leadingIconColor: DS.warning,
            accessory: { ProgressView().controlSize(.small) }
        )
    }
}

extension ContainerActivityTimelineKind {
    /// The symbol of an activity row, the same for services and containers. The colour is not: a container event
    /// takes it from its title.
    var icon: String {
        switch self {
        case .action: return "bolt.fill"
        case .event: return "clock.arrow.circlepath"
        case .log: return "doc.text"
        }
    }
}

/// The app's own icon, masked to the icon shape. Falls back to an SF Symbol when the bundle icon is unavailable.
struct AppIconView: View {
    @Environment(\.displayScale) private var displayScale
    let size: CGFloat
    let cornerRadius: CGFloat

    init(size: CGFloat, cornerRadius: CGFloat) {
        self.size = size
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        if let cgImage = Self.appIconCGImage(pointSize: size, scale: displayScale) {
            Image(decorative: cgImage, scale: displayScale)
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

    /// One decoded image per requested pixel size; a missing icon is remembered too, so the fallback is cheap.
    @MainActor private static var cache: [Int: CGImage?] = [:]

    @MainActor
    private static func appIconCGImage(pointSize: CGFloat, scale: CGFloat) -> CGImage? {
        let key = Int((pointSize * max(scale, 1)).rounded(.up))
        if let cached = cache[key] { return cached }
        let image = loadAppIconCGImage(pointSize: Double(pointSize), scale: Double(scale))
        cache[key] = .some(image)
        return image
    }

    /// Loads the generated raster that best covers the display size from the bundle without UIKit.
    private static func loadAppIconCGImage(pointSize: Double, scale: Double) -> CGImage? {
        let info = Bundle.main.infoDictionary
        let sources = [
            info?["CFBundleIcons"] as? [String: Any],
            info?["CFBundleIcons~ipad"] as? [String: Any]
        ]
        var urls: [String: URL] = [:]
        var candidates: [AppIconRenditionPolicy.Candidate] = []
        for icons in sources {
            guard let icons,
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let files = primary["CFBundleIconFiles"] as? [String]
            else { continue }
            for fileName in files where urls[fileName] == nil {
                guard let url = Bundle.main.url(forResource: fileName, withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@2x", withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@3x", withExtension: "png"),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int
                else { continue }
                urls[fileName] = url
                candidates.append(.init(name: fileName, pixelWidth: width))
            }
        }
        guard let best = AppIconRenditionPolicy.best(from: candidates, pointSize: pointSize, scale: scale),
              let url = urls[best.name],
              let provider = CGDataProvider(url: url as CFURL),
              let image = CGImage(pngDataProviderSource: provider,
                                  decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent)
        else { return nil }
        return image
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
/// The typed password lives only in the sheet, so every way of closing it discards the text.
struct PasswordPromptSheet: View {
    let title: String
    let message: String
    let confirmTitle: String
    var confirmRole: ButtonRole? = nil
    let onConfirm: (String) -> Void
    /// Runs once when the sheet closes without a password, also after a swipe.
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var isAnswered = false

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
                        isAnswered = true
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, role: confirmRole ?? .confirm) {
                        isAnswered = true
                        onConfirm(password)
                        dismiss()
                    }
                    .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onDisappear {
            if !isAnswered { onCancel() }
        }
    }
}
