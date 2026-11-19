import SwiftUI

// MARK: - Welcome Step

struct WelcomeStep: View {
    @Environment(AppViewModel.self) private var viewModel

    let animationTrigger: Int
    let onContinue: () -> Void
    var onDemoMode: (() -> Void)? = nil

    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            scrolls: true,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: DS.cardSpacingOuter) {
                    heroCard
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                    VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                VStack(spacing: AppSpacing.s + 2) {
                    Button(action: onContinue) {
                        Text("Get Started")
                            .font(DS.rowTitleFont)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .tint(DS.accentPrimary)
                    .padding(.horizontal, AppSpacing.m)
                    .accessibilityIdentifier("onboarding.primary")
                    .simultaneousGesture(
                        TapGesture().onEnded { viewModel.triggerHaptic(.light) }
                    )

                    Button {
                        onDemoMode?()
                    } label: {
                        HStack(spacing: AppSpacing.xs + 2) {
                            Image(systemName: "play.circle.fill")
                                .font(DS.rowTitleFont)
                            Text("Try Demo")
                                .font(DS.rowTitleFont)
                        }
                        .foregroundStyle(DS.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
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
        VStack(spacing: AppSpacing.l) {
            heroIcon(size: 90)

            VStack(spacing: AppSpacing.s) {
                Text("Nodex")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .tracking(AppTracking.tightTitle)
                    .foregroundStyle(DS.textPrimary)

                Text("Server monitoring in your pocket.")
                    .font(DS.titleFont)
                    .foregroundStyle(DS.textPrimary)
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
        .padding(.vertical, DS.cardPadding + AppSpacing.xs)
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
        // 0.225 matches iOS app icon corner radius ratio
        AppIconView(
            size: size,
            cornerRadius: size * 0.225,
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
        HStack(spacing: AppSpacing.m) {
            Image(systemName: icon)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.accentPrimary)
                .frame(width: 36, height: 36, alignment: .center)
                .background(
                    DS.accentPrimary.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                )

            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(title)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.cardPadding)
        .padding(.vertical, AppSpacing.m + 2)
    }
}
