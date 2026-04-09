import SwiftUI

extension SettingsView {
    var legalSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Legal & Support",
                subtitle: "Policy links and direct help.",
                icon: "questionmark.circle"
            )
            Card {
                CardRow(
                    title: "Privacy Policy",
                    subtitle: "See how Nodex handles data.",
                    leadingIcon: "hand.raised.fill",
                    leadingIconColor: DS.textSecondary,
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
                    subtitle: "Read the subscription and usage terms.",
                    leadingIcon: "doc.text.fill",
                    leadingIconColor: DS.textSecondary,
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
                    subtitle: "Email support for bugs or account help.",
                    leadingIcon: "envelope.fill",
                    leadingIconColor: DS.textSecondary,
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
            settingsSectionHeader(
                "Reset",
                subtitle: "Erase local app data and start fresh.",
                icon: "trash"
            )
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
