import SwiftUI

extension SettingsView {
    /// One list section per server group; Add Server closes the last one.
    @ViewBuilder
    var serverSection: some View {
        let serverSections = settings.serverSectionsForSwitcher
        if serverSections.isEmpty {
            Card(title: "Servers") {
                CardRow(
                    title: "No servers yet",
                    leadingIcon: "server.rack",
                    leadingIconColor: DS.textSecondary
                )
                addServerRow
            }
        } else {
            ForEach(Array(serverSections.enumerated()), id: \.element.title) { index, section in
                Card(title: title(of: section, isOnlySection: serverSections.count == 1)) {
                    if index == 0, selectedServer == nil {
                        CardRow(title: "No server selected")
                    }
                    ForEach(section.servers) { server in
                        serverRow(server)
                    }
                    if index == serverSections.count - 1 {
                        addServerRow
                    }
                }
            }
        }
    }

    /// "Ungrouped" says something only beside real groups.
    private func title(of section: ServerGroupSection, isOnlySection: Bool) -> String {
        let hasNoGroup = section.servers.allSatisfy { ($0.groupName ?? "").isEmpty }
        return section.title.isEmpty || (isOnlySection && hasNoGroup) ? "Servers" : section.title
    }

    private func serverRow(_ server: HostConfig) -> some View {
        let isSelected = server.id == settings.selectedServerID
        return NavigationLink(value: ServerDetailRoute(serverID: server.id)) {
            CardRow(
                title: server.displayName,
                subtitle: serverListSubtitle(for: server),
                leadingIcon: "server.rack",
                leadingIconColor: isSelected ? DS.accentPrimary : DS.textSecondary,
                accessory: {
                    if settings.isFavoriteServer(server.id) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(DS.warning)
                            .accessibilityLabel("Favourite")
                    }
                    statusPill(isSelected: isSelected)
                        .animation(DS.springSnappy, value: settings.connectionState)
                }
            )
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var addServerRow: some View {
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
                leadingIconColor: DS.accentPrimary,
                action: { showingOnboarding = true }
            )
            .accessibilityIdentifier("settings.addServer")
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
