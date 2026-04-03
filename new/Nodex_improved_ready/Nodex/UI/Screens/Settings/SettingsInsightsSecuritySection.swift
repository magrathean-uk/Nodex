import SwiftUI

extension SettingsView {
    var insightsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Insights")
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
                        subtitle: "Review CPU, memory, and disk trends",
                        leadingIcon: "chart.xyaxis.line",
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
            settingsSectionHeader("Security")
            Card {
                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Key Library",
                        value: "\(count) key\(count == 1 ? "" : "s")",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.accentPrimary,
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
}
