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
            scrolls: false,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: DS.cardSpacingOuter) {
                    heroCard
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Included")
                        VStack(spacing: 0) {
                            WelcomeFeatureRow(
                                icon: "chart.line.uptrend.xyaxis",
                                title: "Live Metrics",
                                subtitle: "CPU, memory, disk, and network in real time"
                            )
                            featureDivider
                            WelcomeFeatureRow(
                                icon: "gearshape.2.fill",
                                title: "Service Control",
                                subtitle: "Start, stop, and restart systemd services"
                            )
                            featureDivider
                            WelcomeFeatureRow(
                                icon: "shippingbox.fill",
                                title: "Docker Insight",
                                subtitle: "Inspect containers, stats, and logs on the go"
                            )
                            featureDivider
                            WelcomeFeatureRow(
                                icon: "lock.shield.fill",
                                title: "Private by Design",
                                subtitle: "Direct SSH only. No cloud relay. No telemetry."
                            )
                        }
                        .glassCard(padding: 0)
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)
                }
                .frame(maxWidth: .infinity, alignment: .top)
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
                        .foregroundStyle(DS.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                    }
                    .staggeredReveal(index: 3, trigger: animationTrigger)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("onboarding.tryDemo")
                    .accessibilityLabel("Try Demo")
                }
            }
        )
    }

    private var heroCard: some View {
        VStack(spacing: 18) {
            heroIcon(size: 90)

            VStack(spacing: 8) {
                Text("Nodex")
                    .font(DS.largeTitleFont)

                Text("Server monitoring in your pocket.")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text("Track health, services, Docker, and logs from one glass-first control surface.")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, DS.cardPadding + 4)
        .glassCard(padding: 0)
    }

    private var featureDivider: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 0.5)
            .padding(.leading, 64)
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
                .font(.headline)
                .foregroundStyle(DS.textSecondary)
                .frame(width: 36, height: 36, alignment: .center)
                .background(Color.primary.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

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
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, 14)
    }
}
