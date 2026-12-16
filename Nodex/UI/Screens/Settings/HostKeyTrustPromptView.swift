import SwiftUI

struct HostKeyTrustPromptView: View {
    let prompt: HostKeyTrustPrompt
    @Environment(HostKeyPromptCenter.self) private var promptCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Host", value: "\(prompt.host):\(prompt.port)")
                    LabeledContent("User", value: prompt.username)
                    LabeledContent("Key type", value: prompt.keyType)
                } footer: {
                    Text("Verify this fingerprint on the server before allowing Nodex to connect.")
                }

                Section {
                    Text(prompt.fingerprint)
                        .font(DS.codeEmphasisFont)
                        .textSelection(.enabled)
                } header: {
                    Text("Fingerprint")
                } footer: {
                    Text("Only trust the new key if you verified it on the server. Decisions are recorded in Settings › Tools › Known Hosts.")
                }
            }
            .listStyle(.insetGrouped)
            .monospacedDigit()
            .navigationTitle("Verify Host Key")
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

    private func respond(trust: Bool) {
        promptCenter.respondToPrompt(id: prompt.id, trust: trust)
        dismiss()
    }
}
