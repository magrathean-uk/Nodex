import SwiftUI

struct HostKeyTrustPromptView: View {
    let prompt: HostKeyTrustPrompt
    @Environment(HostKeyPromptCenter.self) private var promptCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    Text("Trust Host Key?")
                        .font(DS.titleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text("Verify the fingerprint before trusting this server.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                }

                Card {
                    CardRow(title: "Host", value: "\(prompt.host):\(prompt.port)", isMonospaced: true)
                    CardDivider()
                    CardRow(title: "User", value: prompt.username, isMonospaced: true)
                    CardDivider()
                    CardRow(title: "Key type", value: prompt.keyType, isMonospaced: true)
                    CardDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Fingerprint")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                        Text(prompt.fingerprint)
                            .font(DS.metricValueFont)
                            .foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, DS.rowVerticalPadding)
                }

                HStack(spacing: 12) {
                    Button("Cancel") {
                        respond(trust: false)
                    }
                    .buttonStyle(DSSecondaryButtonStyle())

                    Button("Trust") {
                        respond(trust: true)
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                }
            }
            .padding(DS.screenPadding)
        }
        .interactiveDismissDisabled(true)
    }

    private func respond(trust: Bool) {
        promptCenter.respondToPrompt(id: prompt.id, trust: trust)
        dismiss()
    }
}
