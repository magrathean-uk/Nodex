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
            ignoreKeyboard: true,
            content: {
                heroCard
                    .plainListRow()
                    .staggeredReveal(index: 0, trigger: animationTrigger)

                Card(title: "Included") {
                    WelcomeFeatureRow(
                        icon: "chart.line.uptrend.xyaxis",
                        title: "Live Metrics",
                        subtitle: "CPU, memory, disk, and network in real time"
                    )
                    WelcomeFeatureRow(
                        icon: "gearshape.2.fill",
                        title: "Service Control",
                        subtitle: "Start, stop, and restart systemd services"
                    )
                    WelcomeFeatureRow(
                        icon: "shippingbox.fill",
                        title: "Docker Insight",
                        subtitle: "Inspect containers, stats, and logs on the go"
                    )
                    WelcomeFeatureRow(
                        icon: "lock.shield.fill",
                        title: "Private by Design",
                        subtitle: "Direct SSH only. No cloud relay. Only anonymous usage and crash data."
                    )
                }
            },
            bottomBar: {
                VStack(spacing: AppSpacing.s) {
                    Button("Get Started", action: onContinue)
                        .primaryActionButton()
                        .accessibilityIdentifier("onboarding.primary")
                        .simultaneousGesture(
                            TapGesture().onEnded { viewModel.triggerHaptic(.light) }
                        )

                    Button {
                        onDemoMode?()
                    } label: {
                        Label("Try Demo", systemImage: "play.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.large)
                    .staggeredReveal(index: 3, trigger: animationTrigger)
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
                    .font(DS.largeTitleFont)
                    .foregroundStyle(DS.textPrimary)

                Text("Server monitoring in your pocket.")
                    .font(DS.titleFont)
                    .foregroundStyle(DS.textPrimary)
                    .multilineTextAlignment(.center)

                Text("Track health, services, Docker, and logs from one glass-first control surface.")
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.l)
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        // 0.225 matches iOS app icon corner radius ratio
        AppIconView(size: size, cornerRadius: size * 0.225)
    }
}

// MARK: - Welcome Feature Row

private struct WelcomeFeatureRow: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(title)
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(DS.accentPrimary)
        }
    }
}
