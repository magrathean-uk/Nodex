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
            progress: (current: 1, total: 2),
            scrolls: true,
            contentPadding: EdgeInsets(
                top: 0,
                leading: DS.screenPadding,
                bottom: 16,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: false,
            content: {
                VStack(spacing: DS.sectionSpacing) {
                    identityIntroCard
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Identity")
                        Card {
                            VStack(spacing: 0) {
                                InputField(
                                    label: "Server Name",
                                    isFocused: focusedField == .name
                                ) {
                                    TextField("My Server", text: $draft.serverName)
                                        .accessibilityIdentifier("onboarding.serverName")
                                        .focused($focusedField, equals: .name)
                                        .textContentType(.none)
                                        .autocorrectionDisabled()
                                        .onAppear {
                                            if draft.serverName.isEmpty && !draft.host.isEmpty {
                                                draft.serverName = draft.host
                                            }
                                        }
                                }
                                .padding(DS.cardPadding)
                            }
                        }
                    }
                    .staggeredReveal(index: 0, trigger: animationTrigger)

                    // MARK: Address card
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Address")
                        Card {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Host")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.textSecondary)
                                    TextField("192.168.1.100", text: $draft.host)
                                        .accessibilityIdentifier("onboarding.host")
                                        .focused($focusedField, equals: .host)
#if os(iOS)
                                        .textInputAutocapitalization(.never)
#endif
                                        .autocorrectionDisabled()
                                        .textContentType(.none)
                                        .font(DS.inputFont)
                                        .foregroundStyle(DS.textPrimary)
                                        .frame(height: 52)
                                        .padding(.horizontal, 14)
                                        .background(
                                            DS.surfaceSecondary,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    focusedField == .host
                                                        ? Color.primary.opacity(0.6)
                                                        : DS.strokeSubtle,
                                                    lineWidth: 1
                                                )
                                        )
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
                                .frame(maxWidth: .infinity)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Port")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.textSecondary)
                                    TextField("22", text: $portText)
                                        .accessibilityIdentifier("onboarding.port")
                                        .focused($focusedField, equals: .port)
                                        .keyboardType(.numberPad)
                                        .monospacedDigit()
                                        .textContentType(.none)
                                        .font(DS.inputFont)
                                        .foregroundStyle(DS.textPrimary)
                                        .frame(height: 52)
                                        .padding(.horizontal, 14)
                                        .background(
                                            DS.surfaceSecondary,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    focusedField == .port
                                                        ? Color.primary.opacity(0.6)
                                                        : DS.strokeSubtle,
                                                    lineWidth: 1
                                                )
                                        )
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
                                .frame(width: 80)
                            }
                            .padding(DS.cardPadding)
                        }
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)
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
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
            }
        }
    }

    private var identityIntroCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connection basics")
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)
                Text("Give the server a name, then enter its host and SSH port.")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Image(systemName: "server.rack")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
                .frame(width: 42, height: 42)
                .background(Color.primary.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(DS.cardPadding)
        .glassCard(padding: 0)
    }
}
