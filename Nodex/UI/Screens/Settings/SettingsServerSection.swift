import SwiftUI

extension SettingsView {
    var serverSection: some View {
        let listedServers = settings.serversSortedForSwitcher
        return VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Servers")
            Card {
                if listedServers.isEmpty {
                    CardRow(
                        title: "No servers yet",
                        leadingIcon: "server.rack",
                        leadingIconColor: DS.textSecondary
                    )
                } else {
                    ForEach(Array(listedServers.enumerated()), id: \.element.id) { index, server in
                        CardRow(
                            title: server.displayName,
                            subtitle: "\(server.hostname):\(server.port)",
                            leadingIcon: "server.rack",
                            leadingIconColor: DS.textSecondary,
                            action: { editingServer = server },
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

                CardDivider()

                if settings.isDemoMode {
                    CardRow(
                        title: "Add Server",
                        subtitle: "Disabled in demo mode.",
                        leadingIcon: "lock.fill",
                        leadingIconColor: DS.warning,
                        action: { showDemoModeAlert = true }
                    )
                    .accessibilityIdentifier("settings.addServer")
                } else {
                    CardRow(
                        title: "Add Server",
                        leadingIcon: "plus.circle.fill",
                        leadingIconColor: DS.textSecondary,
                        action: { showingOnboarding = true }
                    )
                    .accessibilityIdentifier("settings.addServer")
                }
            }
        }
    }

    func statusPill(for server: HostConfig) -> some View {
        let isActive = server.id == settings.selectedServerID
        let isConnected = isActive && settings.connectionState == .connected
        let text = isConnected ? "Connected" : (isActive ? "Selected" : "Saved")
        let style: DSChipStyle = isConnected ? .statusSuccess : (isActive ? .statusWarning : .statusNeutral)
        let icon = isConnected ? "checkmark.circle.fill" : (isActive ? "clock" : "tray")
        return DSChip(text: text, style: style, icon: icon)
    }
}
