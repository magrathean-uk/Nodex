import SwiftUI

struct FancyProgressBar: View {
    enum Style {
        case determinate(Double)
        case indeterminate
        case pingPong
    }

    let style: Style
    var height: CGFloat = 10
    var gradient: LinearGradient = LinearGradient(
        colors: [Color.blue, Color.purple],
        startPoint: .leading,
        endPoint: .trailing
    )

    @State private var shimmerPhase: CGFloat = 0

    private var styleKey: Int {
        switch style {
        case .determinate: return 0
        case .indeterminate: return 1
        case .pingPong: return 2
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.10))

                switch style {
                case .determinate(let value):
                    let clamped = min(1, max(0, value))
                    Capsule()
                        .fill(gradient)
                        .frame(width: max(2, width * clamped))
                        .shadow(color: Color.blue.opacity(0.25), radius: 6, x: 0, y: 2)
                        .animation(.snappy, value: clamped)

                case .indeterminate:
                    let barWidth = max(18, width * 0.28)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: Color.blue.opacity(0.25), radius: 6, x: 0, y: 2)

                case .pingPong:
                    let barWidth = max(30, width * 0.12)
                    Capsule()
                        .fill(gradient.opacity(0.9))
                        .frame(width: barWidth)
                        .offset(x: (width - barWidth) * shimmerPhase)
                        .shadow(color: Color.blue.opacity(0.25), radius: 6, x: 0, y: 2)
                }
            }
        }
        .frame(height: height)
        .onAppear { startAnimation() }
        .onChange(of: styleKey) { _, _ in startAnimation() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Progress", locale: AppLocalization.locale)))
    }

    private func startAnimation() {
        switch style {
        case .determinate:
            shimmerPhase = 0
        case .indeterminate:
            shimmerPhase = 0
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: false)) {
                shimmerPhase = 1
            }
        case .pingPong:
            shimmerPhase = 0
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                shimmerPhase = 1
            }
        }
    }
}
