import SwiftUI

struct HostKeyTrustPromptView: View {
    let prompt: HostKeyTrustPrompt
    @Environment(HostKeyPromptCenter.self) private var promptCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: DS.cardSpacingOuter) {
                VStack(spacing: AppSpacing.m) {
                    Text("Verify Host Key")
                        .font(DS.largeTitleFont)
                        .foregroundStyle(DS.textPrimary)
                        .accessibilityIdentifier("knownHostsPrompt.sheet")
                    Text("Verify this fingerprint on the server before allowing Nodex to connect.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                }

                Card {
                    CardRow(title: "Host", value: "\(prompt.host):\(prompt.port)", leadingIcon: "server.rack", leadingIconColor: DS.textSecondary, isMonospaced: true)
                    CardDivider()
                    CardRow(title: "User", value: prompt.username, leadingIcon: "person.fill", leadingIconColor: DS.textSecondary, isMonospaced: true)
                    CardDivider()
                    CardRow(title: "Key type", value: prompt.keyType, leadingIcon: "key.fill", leadingIconColor: DS.textSecondary, isMonospaced: true)
                    CardDivider()
                    VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                        Text("Fingerprint")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                        Text(prompt.fingerprint)
                            .font(DS.codeEmphasisFont)
                            .foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, DS.rowVerticalPadding)
                }

                HStack(spacing: AppSpacing.m) {
                    Button("Reject") {
                        respond(trust: false)
                    }
                    .buttonStyle(DSSecondaryButtonStyle())
                    .accessibilityIdentifier("knownHostsPrompt.cancel")

                    Button("Trust") {
                        respond(trust: true)
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .accessibilityIdentifier("knownHostsPrompt.trust")
                }

                VStack(spacing: AppSpacing.xs + 2) {
                    Text("Only trust the new key if you verified it on the server.")
                        .font(DS.captionFont)
                        .foregroundStyle(DS.textTertiary)
                        .multilineTextAlignment(.center)
                    Text("Decisions are recorded in Settings › Tools › Known Hosts.")
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(DS.screenPadding)
            .contentColumn(maxWidth: 480)
        }
        .interactiveDismissDisabled(true)
    }

    private func respond(trust: Bool) {
        promptCenter.respondToPrompt(id: prompt.id, trust: trust)
        dismiss()
    }
}
