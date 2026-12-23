import SwiftUI
import NodexCore

struct HostKeyTrustPromptView: View {
    let prompt: HostKeyTrustPrompt
    @Environment(HostKeyPromptCenter.self) private var promptCenter

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Host", value: "\(prompt.host):\(prompt.port)")
                    LabeledContent("User", value: prompt.username)
                    LabeledContent("Key type", value: prompt.keyType)
                } footer: {
                    Text("This server has not been trusted before. \(HostKeyConfirmationText.verification)")
                }

                Section {
                    Text(prompt.fingerprint)
                        .font(DS.codeEmphasisFont)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("\(HostKeyConfirmationText.presentedLabel) (\(prompt.keyType))")
                } footer: {
                    Text("Reject leaves nothing saved. Decisions are recorded in \(SettingsPlace.knownHosts).")
                }
            }
            .listStyle(.insetGrouped)
            .monospacedDigit()
            .navigationTitle(HostKeyConfirmationText.newIdentityTitle)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("knownHostsPrompt.sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reject", role: .cancel) {
                        respond(trust: false)
                    }
                    .accessibilityIdentifier("knownHostsPrompt.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Trust", role: .confirm) {
                        respond(trust: true)
                    }
                    .accessibilityIdentifier("knownHostsPrompt.trust")
                }
            }
        }
        .interactiveDismissDisabled(true)
    }

    /// The answer takes the prompt off the queue, which closes this sheet. Dismissing it here as well would close
    /// whatever prompt comes next.
    private func respond(trust: Bool) {
        promptCenter.respondToPrompt(id: prompt.id, trust: trust)
    }
}

/// A compact preview of a long value (a fingerprint, say) that can be expanded to read in full and selected.
struct ExpandableValueText: View {
    let value: String
    var font: Font = DS.codeFont
    var collapsedLines: Int = 2
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(value)
                .font(font)
                .foregroundStyle(DS.textSecondary)
                .textSelection(.enabled)
                .lineLimit(expanded ? nil : collapsedLines)
                .fixedSize(horizontal: false, vertical: expanded)
            Button(expanded ? "Show less" : "Show full value") {
                expanded.toggle()
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}
