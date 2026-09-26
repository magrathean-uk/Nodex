import SwiftUI

// MARK: - Monitoring Section (auto-connect + polling combined)

extension SettingsView {
    var monitoringSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Monitoring")
            Card {
                CardRow(
                    title: "Auto-connect",
                    leadingIcon: "bolt.circle",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { settings.autoConnect },
                                set: { settings.setAutoConnect($0) }
                            )
                        )
                        .labelsHidden()
                        .accessibilityLabel("Auto-connect")
                        .tint(DS.accentPrimary)
                    }
                )

                if let active = activeServerBinding {
                    CardDivider()
                    CardRow(
                        title: "Poll interval",
                        leadingIcon: "timer",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            StepperControl(
                                value: active.pollIntervalSeconds,
                                range: 2...120,
                                step: 1,
                                unitSuffix: "s",
                                accessibilityLabel: "poll interval"
                            )
                        }
                    )
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: active.wrappedValue.pollIntervalSeconds)
                    CardDivider()
                    Menu {
                        Picker("", selection: active.alertLookbackMinutes) {
                            Text("15 min").tag(15)
                            Text("30 min").tag(30)
                            Text("60 min").tag(60)
                            Text("120 min").tag(120)
                        }
                        .accessibilityLabel("Alert window")
                    } label: {
                        CardRow(
                            title: "Alert window",
                            value: "\(active.wrappedValue.alertLookbackMinutes) min",
                            leadingIcon: "clock.arrow.circlepath",
                            leadingIconColor: DS.textSecondary,
                            isMonospaced: true,
                            accessory: {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DS.textSecondary)
                                    .padding(.leading, AppSpacing.s)
                                    .padding(.vertical, AppSpacing.s)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: active.wrappedValue.alertLookbackMinutes)
                    CardDivider()
                    CardRow(
                        title: "Public IP lookup",
                        leadingIcon: "network",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Toggle("", isOn: active.publicIPEnabled)
                                .labelsHidden()
                                .accessibilityLabel("Public IP lookup")
                                .tint(DS.accentPrimary)
                        }
                    )
                }
            }
        }
    }

    var activeServerBinding: Binding<HostConfig>? {
        guard let selected = settings.selectedServerID,
            let current = settings.servers.first(where: { $0.id == selected })
        else { return nil }
        return Binding(
            get: { settings.servers.first(where: { $0.id == current.id }) ?? current },
            set: { updated in
                if settings.servers.contains(where: { $0.id == updated.id }) {
                    settings.updateServer(updated)
                }
            }
        )
    }
}
