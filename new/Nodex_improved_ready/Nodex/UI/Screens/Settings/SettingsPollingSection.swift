import SwiftUI

extension SettingsView {
    var pollingSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Polling & Alerts")
            Card {
                if let active = activeServerBinding {
                    CardRow(
                        title: "Poll interval",
                        value: "\(active.wrappedValue.pollIntervalSeconds)s",
                        isMonospaced: true,
                        accessory: {
                            StepperControl(
                                value: active.pollIntervalSeconds,
                                range: 2...120,
                                step: 1,
                                unitSuffix: "s"
                            )
                        }
                    )
                    CardDivider()
                    Menu {
                        Picker("", selection: active.alertLookbackMinutes) {
                            Text("15 min").tag(15)
                            Text("30 min").tag(30)
                            Text("60 min").tag(60)
                            Text("120 min").tag(120)
                        }
                    } label: {
                        CardRow(
                            title: "Alert lookback",
                            value: "\(active.wrappedValue.alertLookbackMinutes) min",
                            isMonospaced: true,
                            accessory: {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DS.textSecondary)
                                    .padding(.leading, 8)
                                    .padding(.vertical, 8)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    CardDivider()
                    CardRow(
                        title: "Public IP lookup",
                        subtitle: "Queries ifconfig.me from the server",
                        accessory: {
                            Toggle("", isOn: active.publicIPEnabled)
                                .labelsHidden()
                                .tint(DS.accentPrimary)
                        }
                    )
                    Text("Intervals below 5s may increase load on your device and server.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                } else {
                    Text("Select a server to adjust polling settings.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    var activeServerBinding: Binding<HostConfig>? {
        guard let selected = settings.selectedServerID,
            let current = settings.servers.first(where: { $0.id == selected })
        else {
            return nil
        }
        return Binding(
            get: {
                settings.servers.first(where: { $0.id == current.id }) ?? current
            },
            set: { updated in
                if settings.servers.contains(where: { $0.id == updated.id }) {
                    settings.updateServer(updated)
                }
            }
        )
    }
}
