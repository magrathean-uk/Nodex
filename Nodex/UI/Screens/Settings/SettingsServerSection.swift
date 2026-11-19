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
                    if selectedServer == nil {
                        CardRow(title: "No server selected")
                        CardDivider()
                    }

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
                                let isSelected = server.id == settings.selectedServerID
                                CardRow(
                                    title: server.displayName,
                                    subtitle: serverListSubtitle(for: server),
                                    leadingIcon: "server.rack",
                                    leadingIconColor: isSelected ? DS.accentPrimary : DS.textSecondary,
                                    action: { editingServer = server },
                                    accessory: {
                                        if settings.isFavoriteServer(server.id) {
                                            Image(systemName: "star.fill")
                                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                                .foregroundStyle(DS.warning)
                                        }
                                        statusPill(isSelected: isSelected)
                                            .animation(DS.springSnappy, value: settings.connectionState)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                            .foregroundStyle(DS.textTertiary)
                                    }
                                )
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    @ViewBuilder
    private func statusPill(isSelected: Bool) -> some View {
        if isSelected {
            switch settings.connectionState {
            case .connected:
                DSChip(text: "Connected", style: .statusSuccess, icon: "checkmark.circle.fill")
            case .connecting:
                DSChip(text: "Connecting", style: .statusWarning, icon: "bolt.horizontal")
            case .disconnected, .error:
                DSChip(text: "Offline", style: .statusNeutral, icon: "wifi.slash")
            }
        } else {
            DSChip(text: "Saved", style: .statusNeutral, icon: "tray")
        }
    }

    func serverListSubtitle(for server: HostConfig) -> String {
        var parts = ["\(server.hostname):\(server.port)"]
        if !server.tags.isEmpty {
            parts.append(server.tags.map { "#\($0)" }.joined(separator: " "))
        }
        return parts.joined(separator: " • ")
    }
}
