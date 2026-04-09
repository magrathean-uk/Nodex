import SwiftUI

extension SettingsView {
    var insightsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Insights",
                subtitle: "Review trends and history from one place.",
                icon: "chart.xyaxis.line"
            )
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
                        subtitle: "Review CPU, memory, and disk trends",
                        leadingIcon: "chart.xyaxis.line",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    var securitySection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader(
                "Security",
                subtitle: "Private keys stay local and reusable.",
                icon: "lock.shield"
            )
            Card {
                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Key Library",
                        subtitle: "Imported keys live in Keychain.",
                        value: "\(count) key\(count == 1 ? "" : "s")",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            DSChip(
                                text: count == 0 ? "Empty" : "\(count) saved",
                                style: count == 0 ? .statusNeutral : .statusSuccess,
                                icon: count == 0 ? "tray" : "checkmark.circle.fill"
                            )
                        }
                    )
                }
                .buttonStyle(.plain)
                CardDivider()
                CardRow(
                    title: "Host key trust",
                    subtitle: "Trust prompts verify fingerprints before connecting.",
                    leadingIcon: "checkmark.shield",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        DSChip(text: "Protected", style: .statusSuccess, icon: "shield.lefthalf.filled")
                    }
                )
            }
        }
    }
}
