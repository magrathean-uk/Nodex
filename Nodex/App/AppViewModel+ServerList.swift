import Foundation
import NodexCore
import SwiftData
import SwiftUI

extension AppViewModel {
    // MARK: - Helpers & Data Management

    /// False when the server could not be saved: nothing was added or selected then.
    @discardableResult
    func addServer(_ server: HostConfig) -> Bool {
        if isDemoMode && server.id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return false
        }
        let saved = serverStore.add(server)
        // Adding after a failed load reads the saved rows and favourites again.
        serversLoadFailed = serverStore.loadFailed
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        guard saved else {
            triggerHaptic(.warning)
            return false
        }
        selectServer(server.id)
        updateSystemSurfaceCatalog()
        return true
    }

    func selectServer(_ id: UUID) {
        if isDemoMode && id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if selectedServerID != id {
            disconnect()
            selectedServerID = id
            serverStore.save()
            updateSystemSurfaceCatalog()
        }
    }

    func switchServerAndReconnect(_ id: UUID) async {
        guard selectedServerID != id else {
            if connectionState != .connected {
                await connect()
            }
            return
        }
        selectServer(id)
        // Demo mode refuses the switch; nothing connects in its place.
        guard selectedServerID == id else { return }
        await connect()
    }

    /// A background or toggle writer's save (tmux, capabilities, distro, journal, monitoring): only the
    /// fields it names, applied to the row as saved when this runs, loaded by `id`; never a copy of the
    /// server taken before an await (ServerPersistenceStore.update(_:_:)). False when the server is gone
    /// (a no-op) or its row could not be saved (nothing changes then).
    @discardableResult
    func updateServerFields(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == id }) else { return false }
        let previous = servers[idx]
        if isDemoMode && id == Self.demoServerConfig.id {
            // Demo changes (tmux, monitoring) last for the session only: the saved row stays
            // the exact fixture, so Exit can tell it from a real server and remove it.
            var server = previous
            for change in changes {
                change.apply(to: &server)
            }
            servers[idx] = server
        } else {
            let saved = serverStore.update(id, changes)
            servers = serverStore.servers
            guard saved else { return false }
        }
        didSaveServer(from: previous)
        return true
    }

    /// The server detail screen's save: the one caller that may change the row's connection
    /// settings and credential references (ServerPersistenceStore.commitCredentials). `secretChanged`: the
    /// credential is another one than before, not the same one in its other slot. `sudoChanged`: the sudo password
    /// was cleared or replaced. `signInIncomplete`: the new password or key could not be saved, so the row still names
    /// the earlier one. False as for updateServerFields.
    @discardableResult
    func commitServerCredentials(
        _ server: HostConfig, secretChanged: Bool = false, sudoChanged: Bool = false, signInIncomplete: Bool = false
    ) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == server.id }) else { return false }
        let previous = servers[idx]
        if isDemoMode && server.id == Self.demoServerConfig.id {
            servers[idx] = server
        } else {
            let saved = serverStore.commitCredentials(server)
            servers = serverStore.servers
            guard saved else { return false }
        }
        var forgetsSudoPassword = sudoChanged
        if let saved = servers.first(where: { $0.id == server.id }) {
            resetCapabilitiesIfTargetChanged(from: previous, to: saved)
            // Nobody has asked the new address yet, so what the old one met does not hold it.
            let addressChanged = saved.hostname != previous.hostname || saved.port != previous.port
            if addressChanged {
                releaseHostKeyHolds(ofDeleted: previous)
            }
            // A saved credential change ends a rejected credential's hold (D40).
            let credentialChanged =
                secretChanged || saved.authMethod != previous.authMethod || saved.username != previous.username
            if credentialChanged {
                sshClient.releaseCredentialHold(saved.id)
            }
            if addressChanged || credentialChanged {
                forgetRefusedSignIn(of: saved.id, addressChanged: addressChanged)
            }
            if addressChanged || saved.username != previous.username {
                // What sudo said belongs to the account it was asked for.
                forgetsSudoPassword = true
                forgetAlertsOfEarlierEndpoint(saved.id)
                // Nor may a check of this server take the earlier credential to the new account by itself.
                if signInIncomplete {
                    sshClient.hold(saved.id, after: .authenticationFailed("The new password or key is not saved yet."))
                }
            }
        }
        // The session's copy would go on answering for the password that was cleared or replaced.
        if forgetsSudoPassword { forgetSudoPassword(of: previous) }
        savedCredentialsDidChange()
        didSaveServer(from: previous, secretChanged: secretChanged, signInIncomplete: signInIncomplete)
        return true
    }

    /// After a server's row changed: refresh the system surfaces; for the selected server, reset the
    /// public IP when its lookup was toggled and reconnect when a connection setting or the secret changed.
    private func didSaveServer(
        from previous: HostConfig, secretChanged: Bool = false, signInIncomplete: Bool = false
    ) {
        updateSystemSurfaceCatalog()
        // A widget row belongs to the endpoint it was checked against (host, port, user).
        if let saved = servers.first(where: { $0.id == previous.id }),
            saved.hostname != previous.hostname || saved.port != previous.port || saved.username != previous.username
        {
            let id = previous.id
            Task { await HealthWidgetCacheWriter.shared.removeRows(serverIDs: [id]) }
        }
        guard previous.id == selectedServerID, let server = servers.first(where: { $0.id == previous.id })
        else { return }

        if previous.publicIPEnabled != server.publicIPEnabled {
            clearPublicIP()
            pollingService.lastSlowPollDate = nil
        }

        // A Keychain slot move alone (the same password re-entered) is not a connection change.
        if secretChanged || ServerReconnectPolicy.requiresReconnect(from: previous, to: server) {
            // Prefetched data (counters for the first CPU and network rates) belongs to the endpoint it was
            // read from, so it is kept only when the host and port are unchanged (issue #26 item 26).
            let sameEndpoint = previous.hostname == server.hostname && previous.port == server.port
            // With an incomplete save the new address would be offered the password or key of the old one. Only the
            // user connects then, or a save that completes the edit.
            disconnect(markManual: signInIncomplete, preservePrefetch: sameEndpoint, closing: previous)
            if !signInIncomplete, canConnectSelectedServer {
                Task { await self.connect(preservePrefetch: sameEndpoint) }
            }
        }
    }

    /// False when the server was not deleted (the demo server, or the saved row could not be removed).
    @discardableResult
    func deleteServer(_ id: UUID) -> Bool {
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return false
        }

        // A refused save keeps the server whole: connection, selection, holds, alert settings and
        // shortcut entries stay as they are.
        let removed = servers.first(where: { $0.id == id })
        guard serverStore.delete(id, metricsStore: metricsStore) else { return false }

        // Disconnect if active
        if selectedServerID == id {
            disconnect(markManual: false)
            selectedServerID = nil
        }
        if let removed {
            releaseHostKeyHolds(ofDeleted: removed)
            forgetSudoPassword(of: removed)
        }

        // Remove alert history for this server
        alertHistoryByServerID.removeValue(forKey: id)
        alertOverridesByServerID.removeValue(forKey: id)
        saveAlertOverrides()
        HealthRuleStore.remove(id)
        ExportFolder.temporary.remove(serverID: id)
        UptimeCheckStore.remove(id)
        removeSavedLogSearches(of: id)
        SudoSuggestionPolicy.remove(id)

        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
        NodexShortcutServiceCatalogStore.removeServices(for: id)
        NodexShortcutContainerCatalogStore.removeContainers(for: id)
        forgetBackgroundAlerts(for: id)

        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        updateSystemSurfaceCatalog()
        return true
    }

    func saveServers() {
        serverStore.save()
        updateSystemSurfaceCatalog()
    }

    /// Publishes nothing: the selection is not restored yet (`setModelContext`).
    func loadServers() {
        serverStore.load()
        serversLoadFailed = serverStore.loadFailed
        guard !serversLoadFailed else { return }
        servers = serverStore.servers
        favoriteServerIDs = serverStore.favoriteServerIDs
    }

    /// Retry on the screen that says the saved servers could not be read.
    func retryServerLoad() {
        guard let modelContext else { return }
        setModelContext(modelContext)
    }

    /// Called from the app entry point to inject the SwiftData context
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        serverStore.setModelContext(context)
        loadServers()
        guard !serversLoadFailed else { return }
        // Demo mode continues only while the saved demo row is exactly the fixture.
        if isDemoMode && serverStore.server(for: Self.demoServerConfig.id) != Self.demoServerConfig {
            isDemoMode = false
        }
        var selection = selectedServerID
        // Older builds left the demo server saved after Exit; drop it while it is untouched.
        if !isDemoMode,
            serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)
        {
            servers = serverStore.servers
            favoriteServerIDs = serverStore.favoriteServerIDs
            if selection == Self.demoServerConfig.id {
                selection = nil
            }
        }
        if selection == nil {
            let lastSelectedID = NodexShortcutServerCatalogStore.selectedServerID()
            selection = (servers.first(where: { $0.id == lastSelectedID }) ?? servers.first)?.id
        }
        // The first publication of this launch, with the servers and the selection as they stay.
        selectedServerID = selection
        updateSystemSurfaceCatalog()
    }

    func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        return serverStore.isFavorite(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        // The demo server is read-only in demo mode; its favourite is not saved either.
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        serverStore.toggleFavorite(id)
        favoriteServerIDs = serverStore.favoriteServerIDs
        updateSystemSurfaceCatalog()
    }

    var serversSortedForSwitcher: [HostConfig] {
        return serverStore.serversSortedForSwitcher
    }

    var serverSectionsForSwitcher: [ServerGroupSection] {
        serverStore.serverSectionsForSwitcher
    }

    func loadAutoConnect() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: userDefaultsAutoConnectKey) == nil {
            autoConnect = true
            defaults.set(true, forKey: userDefaultsAutoConnectKey)
        } else {
            autoConnect = defaults.bool(forKey: userDefaultsAutoConnectKey)
        }
    }

    static func createDefaultServer() -> HostConfig {
        HostConfig(
            id: UUID(),
            displayName: "Demo Server",
            hostname: "192.168.1.100",
            port: 22,
            username: "root",
            authMethod: .none,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60
        )
    }
}
