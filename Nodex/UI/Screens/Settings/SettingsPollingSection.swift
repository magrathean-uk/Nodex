import SwiftUI

extension SettingsView {
    var pollingSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Polling & Alerts",
                subtitle: "Balance refresh speed with server load.",
                icon: "waveform.path.ecg"
            )
            Card {
                if let active = activeServerBinding {
                    CardRow(
                        title: "Poll interval",
                        subtitle: "How often Nodex refreshes live metrics.",
                        value: "\(active.wrappedValue.pollIntervalSeconds)s",
                        leadingIcon: "timer",
                        leadingIconColor: DS.textSecondary,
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
                            title: "Alert window",
                            subtitle: "How far back Nodex should search for issues.",
                            value: "\(active.wrappedValue.alertLookbackMinutes) min",
                            leadingIcon: "clock.arrow.circlepath",
                            leadingIconColor: DS.textSecondary,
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
                        leadingIcon: "network",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Toggle("", isOn: active.publicIPEnabled)
                                .labelsHidden()
                                .tint(.primary)
                        }
                    )
                    CardDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Intervals below 5 seconds may increase load on your device and server.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        DSChip(
                            text: active.wrappedValue.pollIntervalSeconds < 5
                                ? "Heavy polling"
                                : "Balanced polling",
                            style: active.wrappedValue.pollIntervalSeconds < 5
                                ? .statusWarning
                                : .statusSuccess,
                            icon: active.wrappedValue.pollIntervalSeconds < 5
                                ? "exclamationmark.triangle.fill"
                                : "checkmark.circle.fill"
                        )
                    }
                    .padding(.horizontal, DS.cardPadding)
                    .padding(.vertical, 14)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Select a server to adjust polling settings.")
                            .font(DS.rowTitleFont.weight(.semibold))
                            .foregroundStyle(DS.textPrimary)
                        Text("Polling, alert lookback, and public IP lookup are all server-specific.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    .padding(.horizontal, DS.cardPadding)
                    .padding(.vertical, 14)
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
