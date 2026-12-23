import NodexCore
import SwiftUI

// MARK: - Monitoring Section (auto-connect + polling combined)

extension SettingsView {
    @ViewBuilder
    var monitoringSection: some View {
        globalMonitoringCard
        if let active = activeServer {
            serverMonitoringCard(for: active)
        }
    }

    private var globalMonitoringCard: some View {
        Card(title: SettingsScopeLabel.globalTitle, footer: SettingsScopeLabel.globalFooter) {
            Toggle(isOn: Binding(
                get: { settings.autoConnect },
                set: { settings.setAutoConnect($0) }
            )) {
                Label("Auto-connect", systemImage: "bolt.circle")
            }
        }
    }

    private func serverMonitoringCard(for active: HostConfig) -> some View {
        Card(
            title: SettingsScopeLabel.serverTitle(active.displayName),
            footer: SettingsScopeLabel.serverFooter(active.displayName) + " " + PollingCadencePolicy.settingExplanation
        ) {
                Stepper(
                    value: monitoringField(of: active, \.pollIntervalSeconds, ServerFieldChange.pollIntervalSeconds),
                    in: 2...120,
                    step: 1
                ) {
                    HStack {
                        Label("Poll interval", systemImage: "timer")
                        Spacer(minLength: AppSpacing.s)
                        Text("\(active.pollIntervalSeconds)s")
                            .monospacedDigit()
                            .foregroundStyle(DS.textSecondary)
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: active.pollIntervalSeconds)
                    }
                }
                .accessibilityValue("\(active.pollIntervalSeconds) seconds")
                .accessibilityIdentifier("settings.pollInterval")

                Picker(selection: monitoringField(of: active, \.alertLookbackMinutes, ServerFieldChange.alertLookbackMinutes)) {
                    Text("15 min").tag(15)
                    Text("30 min").tag(30)
                    Text("60 min").tag(60)
                    Text("120 min").tag(120)
                } label: {
                    Label("Alert window", systemImage: "clock.arrow.circlepath")
                }
                .pickerStyle(.menu)

                Toggle(isOn: monitoringField(of: active, \.publicIPEnabled, ServerFieldChange.publicIPEnabled)) {
                    Label {
                        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                            Text("Public IP lookup")
                            Text(PublicIPPolicy.lookupExplanation)
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                    } icon: {
                        Image(systemName: "network")
                    }
                }
        }
    }

    var activeServer: HostConfig? {
        guard let selected = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == selected })
    }

    /// One monitoring setting of `server`: reads the row as saved now and saves only that field.
    func monitoringField<Value>(
        of server: HostConfig,
        _ keyPath: KeyPath<HostConfig, Value>,
        _ change: @escaping (Value) -> ServerFieldChange
    ) -> Binding<Value> {
        let id = server.id
        let fallback = server[keyPath: keyPath]
        return Binding(
            get: { settings.servers.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { settings.updateServerFields(id, [change($0)]) }
        )
    }
}
