import SwiftUI

// MARK: - Tools Section (history + security combined)

extension SettingsView {
    var toolsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Tools")
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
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
                .accessibilityIdentifier("settings.metricsHistory")

                CardDivider()

                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Keys",
                        value: count == 0 ? "None" : "\(count)",
                        leadingIcon: "key.horizontal",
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
}
