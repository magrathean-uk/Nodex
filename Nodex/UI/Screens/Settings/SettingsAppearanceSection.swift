import SwiftUI

extension SettingsView {
    var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Appearance")
            Card {
                Menu {
                    Picker("Theme", selection: $themeSelection) {
                        Label("Use Device Settings", systemImage: "gear").tag(0)
                        Label("Light Mode", systemImage: "sun.max").tag(1)
                        Label("Dark Mode", systemImage: "moon").tag(2)
                    }
                } label: {
                    CardRow(
                        title: "Theme",
                        value: themeLabel,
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
