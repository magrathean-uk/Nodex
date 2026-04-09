import SwiftUI

extension SettingsView {
    var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Appearance",
                subtitle: "Match the device or lock the look.",
                icon: "paintbrush"
            )
            Card {
                VStack(alignment: .leading, spacing: DS.contentSpacing) {
                    CardRow(
                        title: "Theme",
                        subtitle: "Use the device setting, or pin a fixed look.",
                        value: themeLabel,
                        leadingIcon: "paintpalette",
                        leadingIconColor: DS.textSecondary
                    )

                    AppSegmentedControl(
                        selection: themeBinding,
                        options: [0, 1, 2],
                        label: { option in
                            switch option {
                            case 0: return "System"
                            case 1: return "Light"
                            case 2: return "Dark"
                            default: return "System"
                            }
                        }
                    )

                    Text("Teslatlas-style surfaces stay readable in any mode. Use system unless you need a fixed presentation for testing or demos.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
                .padding(.horizontal, DS.cardPadding)
                .padding(.vertical, 14)
            }
        }
    }

    var themeLabel: String {
        switch themeSelection {
        case 1: return "Light"
        case 2: return "Dark"
        default: return "System"
        }
    }

    var themeBinding: Binding<Int> {
        Binding(
            get: { themeSelection },
            set: { themeSelection = $0 }
        )
    }
}
