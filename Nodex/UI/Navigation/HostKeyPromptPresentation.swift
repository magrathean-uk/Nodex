import SwiftUI
import NodexCore

private struct HostKeyPromptPresentation: ViewModifier {
    @Environment(HostKeyPromptCenter.self) private var hostKeyPromptCenter
    /// While locked nothing about a host key is shown, and closing a prompt for the lock is no answer to it.
    @Environment(\.appLock) private var appLock
    /// Set when removing a saved host key fails, so it never looks like it worked.
    @State private var removalFailure: String?
    /// The mismatch whose removal failed, kept so Try Again acts on the same server and user.
    @State private var failedRemoval: HostKeyMismatchAlert?
    /// The prompt whose sheet is on screen. By the time a sheet closes the next one in the queue may be active.
    @State private var presentedPromptID: UUID?

    func body(content: Content) -> some View {
        content
            .alert(
                HostKeyConfirmationText.removalFailureTitle(),
                isPresented: Binding(
                    get: { removalFailure != nil },
                    set: { if !$0 { removalFailure = nil } }
                )
            ) {
                if let failed = failedRemoval {
                    Button("Try Again") { removeSavedHostKey(failed) }
                }
                Button("OK", role: .cancel) { failedRemoval = nil }
            } message: {
                Text(removalFailure ?? "")
            }
            .sheet(
                item: Binding(
                    get: { appLock.isLocked ? nil : hostKeyPromptCenter.activePrompt },
                    set: { newValue in
                        // Closing a sheet rejects only the prompt it showed; one already answered stays answered.
                        if !appLock.isLocked, newValue == nil, let presentedPromptID {
                            hostKeyPromptCenter.respondToPrompt(id: presentedPromptID, trust: false)
                        }
                    }
                )
            ) { prompt in
                HostKeyTrustPromptView(prompt: prompt)
                    .onChange(of: prompt.id, initial: true) { _, id in presentedPromptID = id }
            }
            .alert(
                item: Binding(
                    get: { appLock.isLocked ? nil : hostKeyPromptCenter.activeMismatch },
                    set: { _ in if !appLock.isLocked { hostKeyPromptCenter.clearMismatch() } }
                )
            ) { alert in
                Alert(
                    title: Text(HostKeyConfirmationText.changedIdentityTitle),
                    message: Text(HostKeyConfirmationText.changedMessage(
                        host: alert.host,
                        port: alert.port,
                        keyType: alert.keyType,
                        earlier: alert.oldFingerprint,
                        presented: alert.newFingerprint
                    )),
                    primaryButton: .destructive(Text("Remove saved host key")) {
                        removeSavedHostKey(alert)
                    },
                    secondaryButton: .cancel()
                )
            }
    }

    private func removeSavedHostKey(_ alert: HostKeyMismatchAlert) {
        removalFailure = StorePersistence.attempt("remove the saved host key") {
            try KnownHostsStore.shared.remove(
                host: alert.host,
                port: alert.port,
                username: alert.username
            )
        }
        failedRemoval = removalFailure == nil ? nil : alert
    }
}

extension View {
    func hostKeyPromptPresentation() -> some View {
        modifier(HostKeyPromptPresentation())
    }
}
