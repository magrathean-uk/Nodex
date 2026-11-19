import SwiftUI

extension SettingsView {
    var aboutSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("About")
            Card {
                CardRow(
                    title: "Privacy Policy",
                    leadingIcon: "hand.raised.fill",
                    leadingIconColor: DS.textSecondary,
                    action: {
                        if let url = URL(string: "https://magrathean.uk/solutions/nodex/privacy/") {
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
                    leadingIcon: "doc.text.fill",
                    leadingIconColor: DS.textSecondary,
                    action: {
                        if let url = URL(string: "https://magrathean.uk/solutions/nodex/terms/") {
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
                    title: "Contact",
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
        Card {
            CardRow(
                title: "Reset App",
                leadingIcon: "trash.fill",
                leadingIconColor: DS.destructive,
                action: { showResetConfirmation = true }
            )
        }
    }
}
