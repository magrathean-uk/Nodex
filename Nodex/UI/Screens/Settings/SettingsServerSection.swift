import SwiftUI

extension SettingsView {
    var serverSection: some View {
        let listedServers = settings.serversSortedForSwitcher
        return VStack(alignment: .leading, spacing: DS.cardSpacing) {
            settingsSectionHeader("Servers")
            Card {
                if listedServers.isEmpty {
                    Text("No servers configured yet.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(listedServers.enumerated()), id: \.element.id) {
                            index, server in
                            CardRow(
                                title: server.displayName,
                                subtitle: server.hostname,
                                action: {
                                    editingServer = server
                                },
                                accessory: {
                                    if settings.isFavoriteServer(server.id) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                            .foregroundStyle(DS.warning)
                                    }
                                    statusPill(for: server)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                        .foregroundStyle(DS.textTertiary)
                                }
                            )

                            if index != listedServers.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }

                if !settings.servers.isEmpty {
                    CardDivider()
                }

                if settings.isDemoMode {
                    CardRow(
                        title: "Add Server",
                        subtitle: "Disabled in demo mode",
                        leadingIcon: "lock.fill",
                        leadingIconColor: DS.textSecondary,
                        action: { showDemoModeAlert = true }
                    )
                } else {
                    CardRow(title: "Add Server", action: { showingOnboarding = true })
                }
            }
        }
    }

    func statusPill(for server: HostConfig) -> some View {
        let isActive = server.id == settings.selectedServerID
        let isConnected = isActive && settings.connectionState == .connected
        let text = isConnected ? "Active" : (isActive ? "Idle" : "Inactive")
        let style: DSChipStyle =
            isConnected ? .statusSuccess : (isActive ? .statusWarning : .statusNeutral)
        return DSChip(text: text, style: style)
    }
}
