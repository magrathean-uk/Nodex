import SwiftUI

extension SettingsView {
    var connectionSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Connection",
                subtitle: "Reconnect automatically when Nodex opens.",
                icon: "arrow.triangle.2.circlepath"
            )
            Card {
                CardRow(
                    title: "Auto-connect",
                    subtitle: "Reconnect the selected server on launch.",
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
                        .tint(.primary)
                    }
                )
                CardDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("When enabled, Nodex will reconnect to the selected server during launch and after short background interruptions.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                    DSChip(text: settings.autoConnect ? "Auto-connect on" : "Manual reconnect", style: settings.autoConnect ? .statusSuccess : .statusNeutral, icon: settings.autoConnect ? "checkmark.circle.fill" : "hand.wave")
                }
                .padding(.horizontal, DS.cardPadding)
                .padding(.vertical, 14)
            }
        }
    }
}
