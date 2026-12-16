import SwiftUI

// MARK: - Connection Details Step

struct ConnectionDetailsStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var portText: String
    @Binding var authTestStatus: String?
    @Binding var authTestSucceeded: Bool
    @Binding var testPassed: Bool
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
                                let normalizedHost = ServerInputNormalizer.host(newValue)
                                if normalizedHost != newValue {
                                    draft.host = normalizedHost
                                }
                                let previousHost = ServerInputNormalizer.host(oldValue)
                                if draft.serverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || draft.serverName == oldValue
                                    || draft.serverName == previousHost
                                {
                                    draft.serverName = normalizedHost
                                }
                                testPassed = false
                                authTestStatus = nil
                                authTestSucceeded = false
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
                                    fallback: draft.port
                                )
                                draft.port = sanitized.port
                                if portText != sanitized.text {
                                    portText = sanitized.text
                                }
                                testPassed = false
                                authTestStatus = nil
                                authTestSucceeded = false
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
                        portText = "\(draft.port)"
                        onContinue()
                    }
                )
            }
        )
    }
}
