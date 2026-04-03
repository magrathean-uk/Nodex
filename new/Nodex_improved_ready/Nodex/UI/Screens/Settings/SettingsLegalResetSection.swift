import SwiftUI

extension SettingsView {
    var legalSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Legal & Support")
            Card {
                CardRow(
                    title: "Privacy Policy",
                    action: {
                        if let url = URL(string: "https://magrathean.uk/apps/nodex/privacy") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
                CardDivider()
                CardRow(
                    title: "Terms of Service",
                    action: {
                        if let url = URL(string: "https://magrathean.uk/apps/nodex/terms") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
                CardDivider()
                CardRow(
                    title: "Contact Developer",
                    action: {
                        if let url = URL(string: "mailto:contact+nodex@magrathean.uk") {
                            openURL(url)
                        }
                    },
                    accessory: {
                        Image(systemName: "envelope")
                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                            .foregroundStyle(DS.textTertiary)
                    }
                )
            }
        }
    }

    var resetSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Reset")
            Card {
                CardRow(
                    title: "Reset App",
                    subtitle: "Wipes all data and starts fresh.",
                    leadingIcon: "trash.fill",
                    leadingIconColor: DS.destructive,
                    action: { showResetConfirmation = true }
                )
            }
        }
    }
}
