import SwiftUI

// MARK: - Connection Details Step

struct ConnectionDetailsStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var portText: String
    /// An edit of host or port: the last test says nothing about the new address.
    let onEdit: () -> Void
    let onContinue: () -> Void

    enum Field: Hashable {
        case name, host, port
    }
    @FocusState private var focusedField: Field?

    var body: some View {
        OnboardingContainer(
            title: "New Server",
            subtitle: "Configure the server you want Nodex to watch.",
            ignoreKeyboard: false,
            content: {
                Card(title: "Identity", footer: "Give the server a name, then enter its host and SSH port.") {
                    LabeledContent("Server Name") {
                        TextField("My Server", text: $draft.serverName)
                            .accessibilityIdentifier("onboarding.serverName")
                            .focused($focusedField, equals: .name)
                            .textContentType(.none)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .onAppear {
                                if draft.serverName.isEmpty && !draft.host.isEmpty {
                                    draft.serverName = draft.host
                                }
                            }
                    }
                }

                Card(title: "Address") {
                    LabeledContent("Host") {
                        TextField("192.168.1.100", text: $draft.host)
                            .accessibilityIdentifier("onboarding.host")
                            .focused($focusedField, equals: .host)
#if os(iOS)
                            .textInputAutocapitalization(.never)
#endif
                            .autocorrectionDisabled()
                            .textContentType(.none)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: draft.host) { oldValue, newValue in
                                // The text itself stays as typed until the field is left: half an address
                                // ("example.com:", "2001:") would lose its colon.
                                let normalizedHost = ServerInputNormalizer.host(newValue)
                                let previousHost = ServerInputNormalizer.host(oldValue)
                                if draft.serverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || draft.serverName == oldValue
                                    || draft.serverName == previousHost
                                {
                                    draft.serverName = normalizedHost
                                }
                                onEdit()
                            }
                            .onChange(of: focusedField) { oldField, newField in
                                guard oldField == .host, newField != .host else { return }
                                draft.applyTypedAddress()
                                showDraftPort()
                            }
                    }
                    LabeledContent("Port") {
                        TextField("22", text: $portText)
                            .accessibilityIdentifier("onboarding.port")
                            .focused($focusedField, equals: .port)
                            .keyboardType(.numberPad)
                            .monospacedDigit()
                            .textContentType(.none)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: portText) { _, newValue in
                                let sanitized = ServerInputNormalizer.sanitizedPort(
                                    from: newValue,
                                    fallback: ServerInputNormalizer.defaultPort
                                )
                                draft.port = sanitized.port
                                if portText != sanitized.text {
                                    portText = sanitized.text
                                }
                                onEdit()
                            }
                    }
                }
            },
            bottomBar: {
                OnboardingBottomBar(
                    primaryTitle: "Continue",
                    primaryDisabled: draft.normalizedHost.isEmpty,
                    onPrimary: {
                        draft.normalizeConnectionFields()
                        showDraftPort()
                        onContinue()
                    }
                )
            }
        )
    }

    /// Shows a port that came with the address; an empty field keeps showing its default.
    private func showDraftPort() {
        let shown = Int(portText) ?? ServerInputNormalizer.defaultPort
        if shown != draft.port { portText = "\(draft.port)" }
    }
}
