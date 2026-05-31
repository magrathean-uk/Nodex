import SwiftUI

extension SettingsView {
    var serverSection: some View {
        let serverSections = settings.serverSectionsForSwitcher
        return VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Servers")
            Card {
                if serverSections.isEmpty {
                    CardRow(
                        title: "No servers yet",
                        leadingIcon: "server.rack",
                        leadingIconColor: DS.textSecondary
                    )
                } else {
                    ForEach(Array(serverSections.enumerated()), id: \.offset) { sectionIndex, section in
                        if sectionIndex > 0 {
                            CardDivider()
                        }

                        VStack(alignment: .leading, spacing: 0) {
                            Text(section.title)
                                .font(DS.eyebrowFont)
                                .tracking(AppTracking.eyebrow)
                                .textCase(.uppercase)
                                .foregroundStyle(DS.textTertiary)
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.top, AppSpacing.m)
                                .padding(.bottom, AppSpacing.xs)

                            ForEach(Array(section.servers.enumerated()), id: \.element.id) { index, server in
                                CardRow(
                                    title: server.displayName,
                                    subtitle: serverListSubtitle(for: server),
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
                                if index != section.servers.count - 1 {
                                    CardDivider()
                                }
                            }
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

    func serverListSubtitle(for server: HostConfig) -> String {
        var parts = ["\(server.hostname):\(server.port)"]
        if !server.tags.isEmpty {
            parts.append(server.tags.map { "#\($0)" }.joined(separator: " "))
        }
        return parts.joined(separator: " • ")
    }
}
