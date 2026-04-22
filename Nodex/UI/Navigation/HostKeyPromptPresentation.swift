import SwiftUI

private struct HostKeyPromptPresentation: ViewModifier {
    @Environment(HostKeyPromptCenter.self) private var hostKeyPromptCenter

    func body(content: Content) -> some View {
        content
            .sheet(
                item: Binding(
                    get: { hostKeyPromptCenter.activePrompt },
                    set: { newValue in
                        if newValue == nil, let current = hostKeyPromptCenter.activePrompt {
                            hostKeyPromptCenter.respondToPrompt(id: current.id, trust: false)
                        }
                    }
                )
            ) { prompt in
                HostKeyTrustPromptView(prompt: prompt)
            }
            .alert(
                item: Binding(
                    get: { hostKeyPromptCenter.activeMismatch },
                    set: { _ in hostKeyPromptCenter.clearMismatch() }
                )
            ) { alert in
                Alert(
                    title: Text("Host key changed"),
                    message: Text("""
The host key for \(alert.host):\(alert.port) no longer matches what was previously trusted.
Old: \(alert.oldFingerprint)
New: \(alert.newFingerprint)
Verify the server before trusting the new key. Remove saved host key only after confirming the fingerprint out of band.
"""),
                    primaryButton: .destructive(Text("Remove saved host key")) {
                        do {
                            try KnownHostsStore.shared.remove(
                                host: alert.host,
                                port: alert.port,
                                username: alert.username
                            )
                        } catch {
                            // Best-effort; user can retry.
                        }
                    },
                    secondaryButton: .cancel()
                )
            }
    }
}

extension View {
    func hostKeyPromptPresentation() -> some View {
        modifier(HostKeyPromptPresentation())
    }
}
