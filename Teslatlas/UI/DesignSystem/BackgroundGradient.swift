import SwiftUI

struct BackgroundGradient: View {
    enum Style {
        case `default`
        case driving
        case charging
    }

    let style: Style
    let animated: Bool

    init(style: Style = .default, animated: Bool = false) {
        self.style = style
        self.animated = animated
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: gradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if animated {
                LinearGradient(
                    colors: overlayColors,
                    startPoint: .bottomTrailing,
                    endPoint: .topLeading
                )
                .blendMode(.softLight)
                .opacity(0.6)
                .ignoresSafeArea()
            }
        }
    }

    private var gradientColors: [Color] {
        switch style {
        case .default:
            return [Color(.systemBackground), Color(.secondarySystemBackground)]
        case .driving:
            return [Color(.systemBackground), Color.drivingBlue.opacity(0.15)]
        case .charging:
            return [Color(.systemBackground), Color.chargingGreen.opacity(0.16)]
        }
    }

    private var overlayColors: [Color] {
        switch style {
        case .default:
            return [Color.white.opacity(0.12), Color.black.opacity(0.06)]
        case .driving:
            return [Color.drivingBlue.opacity(0.22), Color.white.opacity(0.05)]
        case .charging:
            return [Color.chargingGreen.opacity(0.24), Color.white.opacity(0.05)]
        }
    }
}

extension BackgroundGradient {
    static var `default`: BackgroundGradient { BackgroundGradient(style: .default, animated: false) }
    static var animatedDefault: BackgroundGradient { BackgroundGradient(style: .default, animated: true) }
    static var driving: BackgroundGradient { BackgroundGradient(style: .driving, animated: true) }
    static var charging: BackgroundGradient { BackgroundGradient(style: .charging, animated: true) }
}

extension View {
    func appBackground(_ style: BackgroundGradient = .animatedDefault) -> some View {
        background(style.ignoresSafeArea())
    }
}
