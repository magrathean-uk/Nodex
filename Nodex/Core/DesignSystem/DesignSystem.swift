import SwiftUI

// MARK: - Motion

struct StaggeredRevealModifier<Trigger: Hashable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    /// The pending reveal. A newer trigger or leaving the screen cancels it, so an obsolete reveal never replays.
    @State private var pending: Task<Void, Never>?

    let index: Int
    let trigger: Trigger
    let baseDelay: Double
    let offsetY: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : offsetY)
            .onAppear { animateIn() }
            .onChange(of: trigger) { _, _ in animateIn() }
            .onDisappear {
                pending?.cancel()
                pending = nil
                isVisible = true
            }
    }

    private func animateIn() {
        pending?.cancel()
        guard !reduceMotion else {
            isVisible = true
            return
        }
        isVisible = false
        let delay = baseDelay * Double(index)
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(animation) {
                isVisible = true
            }
        }
    }
}

extension View {
    func staggeredReveal<Trigger: Hashable>(
        index: Int,
        trigger: Trigger,
        baseDelay: Double = 0.04,
        offsetY: CGFloat = 10,
        animation: Animation = DS.contentReveal
    ) -> some View {
        modifier(
            StaggeredRevealModifier(
                index: index,
                trigger: trigger,
                baseDelay: baseDelay,
                offsetY: offsetY,
                animation: animation
            )
        )
    }
}
