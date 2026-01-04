import SwiftUI

private struct ShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let active: Bool
    let cornerRadius: CGFloat
    let speed: Double

    @State private var phase: CGFloat = -0.8

    func body(content: Content) -> some View {
        content
            .overlay {
                if active && !reduceMotion {
                    GeometryReader { proxy in
                        let width = proxy.size.width
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.0),
                                Color.white.opacity(0.35),
                                Color.white.opacity(0.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .rotationEffect(.degrees(15))
                        .frame(width: width * 1.2)
                        .offset(x: phase * width * 2)
                        .mask(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        )
                    }
                    .allowsHitTesting(false)
                    .onAppear { startAnimationIfNeeded() }
                    .onChange(of: active) { _, _ in startAnimationIfNeeded() }
                }
            }
    }

    private func startAnimationIfNeeded() {
        guard active, !reduceMotion else { return }
        phase = -0.8
        withAnimation(.linear(duration: speed).repeatForever(autoreverses: false)) {
            phase = 0.8
        }
    }
}

extension View {
    func shimmering(active: Bool, cornerRadius: CGFloat = AppCornerRadius.card, speed: Double = 1.35) -> some View {
        modifier(ShimmerModifier(active: active, cornerRadius: cornerRadius, speed: speed))
    }
}

struct ShimmerCardPlaceholder: View {
    let lineCount: Int
    let minHeight: CGFloat?
    let isActive: Bool

    init(lineCount: Int = 3, minHeight: CGFloat? = nil, isActive: Bool = true) {
        self.lineCount = lineCount
        self.minHeight = minHeight
        self.isActive = isActive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<lineCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.12))
                    .frame(height: index == 0 ? 18 : 12)
                    .frame(maxWidth: index == 0 ? .infinity : 220, alignment: .leading)
            }
        }
        .padding(AppSpacing.cardPadding)
        .frame(minHeight: minHeight)
        .background(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shimmering(active: isActive)
    }
}
