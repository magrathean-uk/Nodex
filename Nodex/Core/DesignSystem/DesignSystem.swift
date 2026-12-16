import SwiftUI

// MARK: - Motion

struct StaggeredRevealModifier<Trigger: Hashable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    let index: Int
    let trigger: Trigger
    let baseDelay: Double
    let offsetY: CGFloat
    let blurRadius: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : offsetY)
            .blur(radius: isVisible ? 0 : blurRadius)
            .onAppear { animateIn(reset: true) }
            .onChange(of: trigger) { _, _ in animateIn(reset: true) }
    }

    private func animateIn(reset: Bool) {
        guard !reduceMotion else {
            isVisible = true
            return
        }
        if reset {
            isVisible = false
        }
        let delay = baseDelay * Double(index)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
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
        blurRadius: CGFloat = 6,
        animation: Animation = DS.contentReveal
    ) -> some View {
        modifier(
            StaggeredRevealModifier(
                index: index,
                trigger: trigger,
                baseDelay: baseDelay,
                offsetY: offsetY,
                blurRadius: blurRadius,
                animation: animation
            )
        )
    }
}
