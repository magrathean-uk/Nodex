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

    func load() {
        if let context = modelContext {
            let descriptor = FetchDescriptor<ServerConfigRecord>(
                sortBy: [SortDescriptor(\.createdAt)]
            )

            do {
                let records = try context.fetch(descriptor)
                servers = records.map { $0.toHostConfig() }
            } catch {
                logger.error("Server load failed: \(error.localizedDescription)")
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

    /// Returns false when the rows could not be saved; the context's unsaved changes are then
    /// discarded so a later autosave cannot write them.
    @discardableResult
    func save() -> Bool {
        guard let context = modelContext else {
            // Fallback to UserDefaults if context not available
            if let data = try? JSONEncoder().encode(servers) {
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            }
            return true
        }

        // Delete existing records
        let descriptor = FetchDescriptor<ServerConfigRecord>()
        do {
            let existing = try context.fetch(descriptor)
            for record in existing {
                context.delete(record)
            }
        } catch {
            logger.error("Server save failed: \(error.localizedDescription)")
            return false
        }

        // Insert current servers
        for server in servers {
            let record = ServerConfigRecord(from: server)
            context.insert(record)
        }

        do {
            try context.save()
            return true
        } catch {
            logger.error("Server save failed: \(error.localizedDescription)")
            context.rollback()
            return false
        }
    }

    // MARK: - CRUD

    @discardableResult
    func add(_ server: HostConfig) -> UUID {
        guard !servers.contains(where: { $0.id == server.id }) else { return server.id }
        servers.append(server)
        save()
        return server.id
    }

    /// Returns false, keeping the row as saved before, when it could not be saved.
    @discardableResult
    func update(_ server: HostConfig) -> Bool {
        guard let idx = servers.firstIndex(where: { $0.id == server.id }) else { return false }
        let previous = servers[idx]
        servers[idx] = server
        guard save() else {
            servers[idx] = previous
            return false
        }
        return true
    }

    func delete(_ id: UUID, metricsStore: MetricsStore) {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        
        credentialVault.clearServerSecrets(
            serverID: server.id,
            authSecretID: server.authMethod.keychainSecretID,
            sudoSecretID: server.sudoKeychainID
        )
        
        // Cleanup metrics
        metricsStore.clearRecords(for: id)
        
        // Trust records are keyed by host and port, not by user, so keep the record
        // while another saved server still connects to the same host and port.
        let trustKey = KnownHostKeyRecord.makeKey(host: server.hostname, port: server.port)
        let trustStillInUse = servers.contains {
            $0.id != id && KnownHostKeyRecord.makeKey(host: $0.hostname, port: $0.port) == trustKey
        }
        if !trustStillInUse {
            do {
                try KnownHostsStore.shared.remove(
                    host: server.hostname,
                    port: server.port,
                    username: server.username
                )
            } catch {
                logger.error("Host key removal failed: \(error.localizedDescription)")
            }
        }
        
        // Remove from servers array and favorites
        servers.removeAll { $0.id == id }
        favoriteServerIDs.remove(id)
        saveFavorites()
        save()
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
        return true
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
        delete(fixture.id, metricsStore: metricsStore)
        return true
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
        var didChange = false

        for server in servers {
            var updated = server
            let targetAuthID = KeychainID.auth(for: server.id)
            // Both auth slots are canonical: only older IDs move, so loading never deletes an item a
            // saved row may still reference.
            let canonicalAuthIDs = [targetAuthID, CredentialIdentifiers.alternateAuth(for: server.id)]
            switch server.authMethod {
            case .password(let id) where !canonicalAuthIDs.contains(id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .password(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyData(let id) where !canonicalAuthIDs.contains(id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .keyData(keychainID: targetAuthID)
                    didChange = true
                }
            default:
                break
            }

            if let sudoID = server.sudoKeychainID {
                let targetSudoID = KeychainID.sudo(for: server.id)
                if migrateKeychainData(from: sudoID, to: targetSudoID) {
                    updated.sudoKeychainID = targetSudoID
                    didChange = true
                }
            }

            updatedServers.append(updated)
        }

        if didChange {
            servers = updatedServers
            save()
        }
    }

    private func migrateKeychainData(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return false }
        do {
            return try credentialVault.migrateSecret(from: oldID, to: newID) == newID
        } catch {
            return false
        }
    }
}
