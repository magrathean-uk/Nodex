import SwiftUI

// MARK: - Welcome Step

struct WelcomeStep: View {
    let animationTrigger: Int
    let onContinue: () -> Void
    var onDemoMode: (() -> Void)? = nil

    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)

                    // Hero section
                    VStack(spacing: 16) {
                        ViewThatFits(in: .vertical) {
                            heroIcon(size: 96)
                            heroIcon(size: 80)
                            heroIcon(size: 68)
                        }
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                        VStack(spacing: 6) {
                            Text("Nodex")
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))

                            Text("Server monitoring\nin your pocket.")
                                .font(.title3)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(2)
                        }
                        .staggeredReveal(index: 1, trigger: animationTrigger)
                    }

                    Spacer(minLength: 24)

                    // Feature list
                    VStack(spacing: 0) {
                        WelcomeFeatureRow(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "Live Metrics",
                            subtitle: "CPU, memory, disk & network in real time"
                        )
                        featureDivider
                        WelcomeFeatureRow(
                            icon: "gearshape.2.fill",
                            title: "Service Control",
                            subtitle: "Start, stop & restart systemd services"
                        )
                        featureDivider
                        WelcomeFeatureRow(
                            icon: "lock.shield.fill",
                            title: "Private & Secure",
                            subtitle: "No telemetry — data stays on your device"
                        )
                    }
                    .liquidGlass(padding: 0)
                    .staggeredReveal(index: 2, trigger: animationTrigger)

                    Spacer(minLength: 16)
                }
                .padding(.horizontal, DS.screenPadding)
            },
            bottomBar: {
                VStack(spacing: 10) {
                    OnboardingBottomBar(primaryTitle: "Get Started", onPrimary: onContinue)

                    Button {
                        onDemoMode?()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.circle.fill")
                                .font(.body)
                            Text("Try Demo")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(DS.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                    }
                    .staggeredReveal(index: 3, trigger: animationTrigger)
                }
            }
        )
    }

    private var featureDivider: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 0.5)
            .padding(.leading, 56)
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        AppIconView(
            size: size,
            cornerRadius: size * 0.22,
            shadowRadius: 16,
            shadowOffset: CGSize(width: 0, height: 8)
        )
    }
}

// MARK: - Welcome Feature Row

private struct WelcomeFeatureRow: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(DS.accent)
                .frame(width: 28, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
