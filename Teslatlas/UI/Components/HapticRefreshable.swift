import SwiftUI

private struct HapticRefreshableModifier: ViewModifier {
    let action: () async -> Void
    @State private var hapticTrigger = 0

    func body(content: Content) -> some View {
        content
            .refreshable {
                hapticTrigger += 1
                await action()
            }
            .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
    }
}

extension View {
    func hapticRefreshable(_ action: @escaping () async -> Void) -> some View {
        modifier(HapticRefreshableModifier(action: action))
    }
}
