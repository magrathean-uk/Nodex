import SwiftUI

extension SettingsView {
    var connectionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Connection")
            Card {
                CardRow(
                    title: "Auto-connect",
                    accessory: {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { settings.autoConnect },
                                set: { settings.setAutoConnect($0) }
                            )
                        )
                        .labelsHidden()
                        .tint(DS.accentPrimary)
                    }
                )
            }
        }
    }
}
