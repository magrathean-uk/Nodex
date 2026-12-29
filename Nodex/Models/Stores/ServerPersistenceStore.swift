//
//  ServerPersistenceStore.swift
//  Nodex
//
//  Owns server CRUD, SwiftData/UserDefaults persistence, keychain migration,
//  and favorite server management.
//

import Foundation
import NodexCore
import Security
import SwiftData
import os

private let logger = Logger.store

@MainActor
final class ServerPersistenceStore {

    private(set) var servers: [HostConfig] = []
    private(set) var favoriteServerIDs: Set<UUID> = []
    /// The last load could not read the saved rows, so an empty `servers` does not mean there are none.
    /// Nothing is saved or pruned until a load succeeds, because a save deletes every row that is not in `servers`.
    private(set) var loadFailed = false
    /// What only the row knew of a server whose deletion is not saved yet, for `restage`.
    private var fieldsOfDeletedRows: [UUID: RowOnlyFields] = [:]

    private var modelContext: ModelContext?
    private let credentialVault: any CredentialVault
    /// The Keychain's status for one item ID; only errSecItemNotFound means absent.
    private let secretLookup: (String) -> OSStatus
    private let userDefaultsServersKey = "com.nodex.servers"
    private let userDefaultsFavoriteServersKey = "com.nodex.favoriteServers"

    init(
        credentialVault: any CredentialVault = AppCredentialStore.live,
        secretLookup: @escaping (String) -> OSStatus = KeychainHelper.lookupStatus(id:)
    ) {
        self.credentialVault = credentialVault
        self.secretLookup = secretLookup
    }

    // MARK: - Context Setup

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Load

    func load(
        fetch: (ModelContext) throws -> [ServerConfigRecord] = {
            try $0.fetch(FetchDescriptor<ServerConfigRecord>(sortBy: [SortDescriptor(\.createdAt)]))
        }
    ) {
        if let context = modelContext {
            do {
                let records = try fetch(context)
                servers = records.map { $0.toHostConfig() }
                loadFailed = false
            } catch {
                logger.error("Server load failed: \(error.localizedDescription)")
                loadFailed = true
                return
            }
        } else {
            // Fallback to UserDefaults if context not available
            if let data = UserDefaults.standard.data(forKey: userDefaultsServersKey),
                let decoded = try? JSONDecoder().decode([HostConfig].self, from: data)
            {
                servers = decoded
            }
        }

        normalizeKeychainIDsIfNeeded()
        loadFavorites()
        pruneFavorites()
    }

    // MARK: - Save

    /// Returns false when the rows could not be saved. The shared context is never rolled back: it
    /// also holds other stores' pending changes (a Key Library deletion, metrics). update and
    /// commitCredentials put their row back instead (replace).
    @discardableResult
    func save(commit: (ModelContext) throws -> Void = { try $0.save() }) -> Bool {
        guard let context = modelContext else {
            // Fallback to UserDefaults if context not available
            if let data = try? JSONEncoder().encode(servers) {
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            }
            return true
        }

        do {
            try stage(servers, in: context)
            try commit(context)
            fieldsOfDeletedRows = [:]
            return true
        } catch {
            logger.error("Server save failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Brings the context's server rows in line with `servers`; written by the next successful save. A row that says
    /// the same already is left alone, and a changed one keeps what a `HostConfig` does not hold.
    private func stage(_ servers: [HostConfig], in context: ModelContext) throws {
        guard !loadFailed else { throw ServerPersistenceStoreError.notLoaded }
        var rows: [UUID: ServerConfigRecord] = [:]
        for record in try context.fetch(FetchDescriptor<ServerConfigRecord>()) { rows[record.id] = record }
        for server in servers {
            if let record = rows.removeValue(forKey: server.id) {
                let saved = record.toHostConfig()
                // The second look: a row cannot tell some sets of capabilities from none, and reads them as none.
                if saved != server, saved != ServerConfigRecord(from: server).toHostConfig() { record.apply(server) }
            } else {
                let record = ServerConfigRecord(from: server)
                fieldsOfDeletedRows[server.id]?.restore(to: record)
                context.insert(record)
            }
        }
        for (id, record) in rows {
            fieldsOfDeletedRows[id] = RowOnlyFields(of: record)
            context.delete(record)
        }
    }

    // MARK: - Reset

    /// Reset App: deletes the server, trusted host key, host key audit and key library rows in one save,
    /// and forgets the servers and favourites. Returns false, with the servers still listed because their
    /// rows remain, when it could not be saved; running it again is safe.
    func reset(save: (ModelContext) throws -> Void = { try $0.save() }) -> Bool {
        if let context = modelContext {
            do {
                // Rows a refused save left staged here would otherwise be autosaved after the reset.
                if context.hasChanges { try context.save() }
                try StorePersistence.commitThrowing(context, changes: { scratch in
                    try deleteRows(ServerConfigRecord.self, in: scratch)
                    try deleteRows(KnownHostKeyRecord.self, in: scratch)
                    try deleteRows(KnownHostTrustEventRecord.self, in: scratch)
                    try deleteRows(SSHKeyRecord.self, in: scratch)
                }, save: save)
            } catch {
                logger.error("Reset failed, rows kept: \(error.localizedDescription)")
                return false
            }
        }
        servers = []
        favoriteServerIDs = []
        fieldsOfDeletedRows = [:]
        loadFailed = false
        return true
    }

    private func deleteRows<Model: PersistentModel>(_: Model.Type, in context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<Model>()) {
            context.delete(row)
        }
    }

    // MARK: - CRUD

    /// After a failed load the saved rows are read once more first; the server is not added while they
    /// still cannot be read. Returns false, with the list as before, when the server could not be saved.
    @discardableResult
    func add(_ server: HostConfig) -> Bool {
        if loadFailed { load() }
        guard !loadFailed else { return false }
        guard !servers.contains(where: { $0.id == server.id }) else { return true }
        let before = servers
        servers.append(server)
        guard save() else {
            restage(previous: before)
            return false
        }
        return true
    }

    /// A background or toggle writer's save (tmux, capabilities, distro, journal, monitoring): only the
    /// fields it names, applied to the row saved under `id` when the write runs, never to a copy the
    /// caller took before an await. No ServerFieldChange names a connection or credential field: only
    /// commitCredentials (the detail screen's save), add (a new server) and delete change those.
    /// A no-op returning false when the row is gone; true without a save when nothing changes; false,
    /// keeping the row as saved before, when it could not be saved.
    @discardableResult
    func update(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
        guard let stored = server(for: id) else { return false }
        var server = stored
        for change in changes {
            change.apply(to: &server)
        }
        guard server != stored else { return true }
        return replace(server)
    }

    /// The server detail screen's commit: the one save that may change the row's connection
    /// settings and credential references. The fields only background and toggle writers change keep
    /// their values as saved now: the screen loads them when it opens and never edits them, so a write
    /// that lands while it is open stays. Returns false, keeping the row as saved before, when it could
    /// not be saved.
    @discardableResult
    func commitCredentials(_ server: HostConfig) -> Bool {
        guard let stored = self.server(for: server.id) else { return false }
        var committed = server
        for change in ServerFieldChange.writerOnlyFields(of: stored) {
            change.apply(to: &committed)
        }
        return replace(committed)
    }

    private func replace(_ server: HostConfig) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == server.id }) else { return false }
        let previous = servers[idx]
        servers[idx] = server
        guard save() else {
            restage(previous: servers.map { $0.id == server.id ? previous : $0 })
            return false
        }
        // The old host and port stay trusted until the new row is saved, and only for an edit that
        // names a complete new host and port.
        let complete = !server.hostname.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(server.port)
        if complete, trustKey(of: previous) != trustKey(of: server) {
            removeTrustIfUnused(previous)
        }
        return true
    }

    /// Puts `saved` back as the server list, in memory and in the context, after a refused save: only
    /// the server rows go back, so autosave writes them as saved before and every other pending change
    /// in the shared context stays.
    private func restage(previous saved: [HostConfig]) {
        servers = saved
        if let context = modelContext {
            do {
                try stage(servers, in: context)
                fieldsOfDeletedRows = [:]
            } catch {
                logger.error("Server revert failed: \(error.localizedDescription)")
            }
        }
    }

    private func trustKey(of server: HostConfig) -> String {
        KnownHostKeyRecord.makeKey(host: server.hostname, port: server.port)
    }

    /// Trust records are keyed by host and port, not by user, so the record stays while another saved
    /// server still connects to the same host and port. Call after the row change is saved.
    private func removeTrustIfUnused(_ gone: HostConfig) {
        guard !servers.contains(where: { trustKey(of: $0) == trustKey(of: gone) }) else { return }
        do {
            try KnownHostsStore.shared.remove(host: gone.hostname, port: gone.port, username: gone.username)
        } catch {
            logger.error("Host key removal failed: \(error.localizedDescription)")
        }
    }

    /// Saves the row's deletion first; only a saved deletion clears the server's secrets, metrics,
    /// favourite and host-key record (kept while another saved server uses the same host and port).
    /// Returns false, with the row and its credentials as before, when it could not be saved.
    @discardableResult
    func delete(_ id: UUID, metricsStore: MetricsStore) -> Bool {
        guard let server = servers.first(where: { $0.id == id }) else { return false }
        let before = servers
        servers.removeAll { $0.id == id }
        guard save() else {
            restage(previous: before)
            return false
        }

        credentialVault.clearServerSecrets(
            serverID: server.id,
            authSecretID: server.authMethod.keychainSecretID,
            sudoSecretID: server.sudoKeychainID
        )
        metricsStore.clearRecords(for: id)
        removeTrustIfUnused(server)
        favoriteServerIDs.remove(id)
        saveFavorites()
        return true
    }

    // MARK: - Demo fixture

    /// Adds `fixture` (the demo server) for demo mode, or reuses a saved row that still
    /// equals it exactly. Returns false, changing nothing, when a different server is
    /// saved under its ID: older builds let users edit the demo server into a real one.
    func addFixture(_ fixture: HostConfig) -> Bool {
        if let saved = server(for: fixture.id) {
            return saved == fixture
        }
        add(fixture)
        return server(for: fixture.id) == fixture
    }

    /// Removes the saved copy of `fixture` (on Exit from demo mode, and on load for strays
    /// left by older builds) only while every field still equals the fixture and no credential
    /// may be stored under its ID. Any Keychain answer other than "not found" (for example a
    /// locked device) counts as a stored credential. A row the user edited may now be a real
    /// server, so it is left for manual deletion.
    @discardableResult
    func removeUntouchedFixture(_ fixture: HostConfig, metricsStore: MetricsStore) -> Bool {
        guard let saved = server(for: fixture.id), saved == fixture else { return false }
        let credentialIDs = [
            KeychainID.auth(for: fixture.id),
            KeychainID.authPassphrase(for: fixture.id),
            KeychainID.sudo(for: fixture.id),
        ]
        guard credentialIDs.allSatisfy({ secretLookup($0) == errSecItemNotFound }) else { return false }
        return delete(fixture.id, metricsStore: metricsStore)
    }

    func server(for id: UUID) -> HostConfig? {
        servers.first { $0.id == id }
    }

    // MARK: - Favorites

    func isFavorite(_ id: UUID) -> Bool {
        favoriteServerIDs.contains(id)
    }

    func toggleFavorite(_ id: UUID) {
        if favoriteServerIDs.contains(id) {
            favoriteServerIDs.remove(id)
        } else {
            favoriteServerIDs.insert(id)
        }
        saveFavorites()
    }

    /// Forgets the favourites in memory; Reset App calls it because a refused reset() keeps them, and the
    /// next toggle would save them again. Reset App removes the saved copy with its other preferences.
    func clearFavorites() {
        favoriteServerIDs = []
    }

    var serversSortedForSwitcher: [HostConfig] {
        servers.sorted { lhs, rhs in
            let leftFavorite = favoriteServerIDs.contains(lhs.id)
            let rightFavorite = favoriteServerIDs.contains(rhs.id)
            if leftFavorite != rightFavorite {
                return leftFavorite && !rightFavorite
            }
            let leftGroup = lhs.groupName ?? ""
            let rightGroup = rhs.groupName ?? ""
            let groupOrder = leftGroup.localizedCaseInsensitiveCompare(rightGroup)
            if groupOrder != .orderedSame {
                if leftGroup.isEmpty { return false }
                if rightGroup.isEmpty { return true }
                return groupOrder == .orderedAscending
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    var serverSectionsForSwitcher: [ServerGroupSection] {
        var grouped: [String: [HostConfig]] = [:]
        for server in serversSortedForSwitcher {
            let title = server.groupName ?? "Ungrouped"
            grouped[title, default: []].append(server)
        }

        return grouped.keys.sorted { lhs, rhs in
            if lhs == "Ungrouped" { return false }
            if rhs == "Ungrouped" { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        .map { title in
            ServerGroupSection(title: title, servers: grouped[title] ?? [])
        }
    }

    // MARK: - Private

    private func loadFavorites() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsFavoriteServersKey),
            let decoded = try? JSONDecoder().decode([UUID].self, from: data)
        else {
            favoriteServerIDs = []
            return
        }
        favoriteServerIDs = Set(decoded)
    }

    private func saveFavorites() {
        guard !loadFailed else { return }
        if let data = try? JSONEncoder().encode(Array(favoriteServerIDs)) {
            UserDefaults.standard.set(data, forKey: userDefaultsFavoriteServersKey)
        }
    }

    private func pruneFavorites() {
        let validIDs = Set(servers.map(\.id))
        let pruned = favoriteServerIDs.intersection(validIDs)
        if pruned != favoriteServerIDs {
            favoriteServerIDs = pruned
            saveFavorites()
        }
    }

    private func normalizeKeychainIDsIfNeeded() {
        guard !servers.isEmpty else { return }
        var updatedServers: [HostConfig] = []
        /// Copied, not moved: the saved rows read the old items until the new references are saved.
        var copies: [(oldID: String, newID: String)] = []

        for server in servers {
            var updated = server
            let targetAuthID = KeychainID.auth(for: server.id)
            // Both auth slots are canonical: only older IDs move, so loading never deletes an item a
            // saved row may still reference.
            let canonicalAuthIDs = [targetAuthID, CredentialIdentifiers.alternateAuth(for: server.id)]
            switch server.authMethod {
            case .password(let id) where !canonicalAuthIDs.contains(id):
                if copyKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .password(keychainID: targetAuthID)
                    copies.append((id, targetAuthID))
                }
            case .keyData(let id) where !canonicalAuthIDs.contains(id):
                if copyKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .keyData(keychainID: targetAuthID)
                    copies.append((id, targetAuthID))
                }
            default:
                break
            }

            if let sudoID = server.sudoKeychainID {
                let targetSudoID = KeychainID.sudo(for: server.id)
                if copyKeychainData(from: sudoID, to: targetSudoID) {
                    updated.sudoKeychainID = targetSudoID
                    copies.append((sudoID, targetSudoID))
                }
            }

            updatedServers.append(updated)
        }

        guard !copies.isEmpty else { return }
        let before = servers
        servers = updatedServers
        if save() {
            for copy in copies { credentialVault.clearAuthSecret(id: copy.oldID) }
        } else {
            // The rows still name the old items, which are all there. The next launch tries again.
            restage(previous: before)
            for copy in copies { credentialVault.clearAuthSecret(id: copy.newID) }
        }
    }

    private func copyKeychainData(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return false }
        do {
            return try credentialVault.copySecret(from: oldID, to: newID) == newID
        } catch {
            return false
        }
    }
}

/// The fields of a server row that a `HostConfig` does not hold. The creation date gives the list its order.
private struct RowOnlyFields {
    let createdAt: Date
    let lastConnectedAt: Date?
    let hasLsblkJSON: Bool
    let hasIPJSON: Bool

    init(of record: ServerConfigRecord) {
        createdAt = record.createdAt
        lastConnectedAt = record.lastConnectedAt
        hasLsblkJSON = record.hasLsblkJSON
        hasIPJSON = record.hasIPJSON
    }

    func restore(to record: ServerConfigRecord) {
        record.createdAt = createdAt
        record.lastConnectedAt = lastConnectedAt
        record.hasLsblkJSON = hasLsblkJSON
        record.hasIPJSON = hasIPJSON
    }
}

enum ServerPersistenceStoreError: LocalizedError {
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "The saved servers could not be read, so nothing was changed."
        }
    }
}

/// One field a background or toggle writer owns. A writer names only what it changed, and
/// ServerPersistenceStore.update(_:_:) applies it to the row as saved when the write runs. No case can
/// express a connection or credential field.
enum ServerFieldChange: Equatable, Sendable {
    case tmuxEnabled(Bool)
    case tmuxSessionName(String?)
    case capabilities(ServerCapabilities?)
    case distro(DistroFamily)
    case journalUseRoot(Bool)
    case pollIntervalSeconds(Int)
    case alertLookbackMinutes(Int)
    case publicIPEnabled(Bool)

    func apply(to server: inout HostConfig) {
        switch self {
        case .tmuxEnabled(let value): server.tmuxEnabled = value
        case .tmuxSessionName(let value): server.tmuxSessionName = value
        case .capabilities(let value): server.capabilities = value
        case .distro(let value): server.distro = value
        case .journalUseRoot(let value): server.journalUseRoot = value
        case .pollIntervalSeconds(let value): server.pollIntervalSeconds = value
        case .alertLookbackMinutes(let value): server.alertLookbackMinutes = value
        case .publicIPEnabled(let value): server.publicIPEnabled = value
        }
    }

    /// The values in `server` of the fields only these writers change.
    static func writerOnlyFields(of server: HostConfig) -> [ServerFieldChange] {
        [
            .tmuxEnabled(server.tmuxEnabled),
            .tmuxSessionName(server.tmuxSessionName),
            .capabilities(server.capabilities),
            .distro(server.distro),
            .journalUseRoot(server.journalUseRoot),
            .pollIntervalSeconds(server.pollIntervalSeconds),
            .alertLookbackMinutes(server.alertLookbackMinutes),
            .publicIPEnabled(server.publicIPEnabled),
        ]
    }
}
