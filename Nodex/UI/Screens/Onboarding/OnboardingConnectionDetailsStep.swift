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
                bottom: AppSpacing.l,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: false,
            content: {
                VStack(spacing: DS.sectionSpacing) {
                    identityIntroCard
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
                        DSSectionHeader(title: "Address")
                        Card {
                            HStack(spacing: AppSpacing.m) {
                                addressField(
                                    label: "Host",
                                    isFocused: focusedField == .host
                                ) {
                                    TextField("192.168.1.100", text: $draft.host)
                                        .accessibilityIdentifier("onboarding.host")
                                        .focused($focusedField, equals: .host)
#if os(iOS)
                                        .textInputAutocapitalization(.never)
#endif
                                        .autocorrectionDisabled()
                                        .textContentType(.none)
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

                                addressField(
                                    label: "Port",
                                    isFocused: focusedField == .port
                                ) {
                                    TextField("22", text: $portText)
                                        .accessibilityIdentifier("onboarding.port")
                                        .focused($focusedField, equals: .port)
                                        .keyboardType(.numberPad)
                                        .monospacedDigit()
                                        .textContentType(.none)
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
        HStack(spacing: AppSpacing.l) {
            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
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
                .foregroundStyle(DS.accentPrimary)
                .frame(width: 42, height: 42)
                .background(
                    DS.accentPrimary.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                )
        }
        .padding(DS.cardPadding)
        .glassCard(padding: 0)
    }

    @ViewBuilder
    private func addressField<Field: View>(
        label: String,
        isFocused: Bool,
        @ViewBuilder field: () -> Field
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
            Text(label)
                .font(DS.sectionFont)
                .foregroundStyle(DS.textSecondary)

            field()
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .frame(height: AppLayout.buttonHeight)
                .padding(.horizontal, AppSpacing.l)
                .background(
                    DS.surfaceSecondary,
                    in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                        .stroke(
                            isFocused ? DS.accentPrimary : DS.strokeSubtle,
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
                .animation(DS.microFade, value: isFocused)
        }
    }
}
