import SwiftUI

// MARK: - Components

struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [.appBackgroundStart, .appBackgroundEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    let content: Content
    
    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    
    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.thinMaterial)
                    .opacity(colorScheme == .dark ? 0.6 : 0.8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.1 : 0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func glassCardStyle(padding: CGFloat = 16) -> some View {
        GlassCard(padding: padding) { self }
    }
}

// MARK: - Haptic Feedback

enum HapticManager {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private static let selectionFeedback = UISelectionFeedbackGenerator()
    private static let notificationFeedback = UINotificationFeedbackGenerator()
    
    static func prepare() {
        lightImpact.prepare()
        mediumImpact.prepare()
        selectionFeedback.prepare()
    }
    
    static func lightTap() {
        lightImpact.impactOccurred()
    }
    
    static func mediumTap() {
        mediumImpact.impactOccurred()
    }
    
    static func heavyTap() {
        heavyImpact.impactOccurred()
    }
    
    static func selection() {
        selectionFeedback.selectionChanged()
    }
    
    static func success() {
        notificationFeedback.notificationOccurred(.success)
    }
    
    static func warning() {
        notificationFeedback.notificationOccurred(.warning)
    }
    
    static func error() {
        notificationFeedback.notificationOccurred(.error)
    }
}

// MARK: - Layout Shell

struct AppShell<Content: View, Footer: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isKeyboardVisible = false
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
                if !isKeyboardVisible {
                    footer
                        .frame(maxWidth: sizeClass == .regular ? 700 : .infinity)
                        .padding(.horizontal, sizeClass == .regular ? 24 : 0)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { isKeyboardVisible = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { isKeyboardVisible = false }
            }
    }
}

// MARK: - Scroll Offset tracking

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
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
        self.refreshable {
            HapticManager.mediumTap()
            await action()
            HapticManager.success()
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Centralised feature flag definitions for Nodex.
struct FeatureFlags {
    /// When `true`, the Docker user interface (tab item, navigation routes)
    /// will be presented in the application. Setting this to `false`
    /// effectively hides Docker from the UI while retaining the underlying
    /// implementation. Defaults to `false`.
    static let dockerUIEnabled: Bool = false
}
