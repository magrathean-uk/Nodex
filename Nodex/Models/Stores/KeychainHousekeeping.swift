import Foundation
import NodexCore
import os

/// Launch work on the saved secrets: the access class of old items, and items that nothing can reach any more.
@MainActor
enum KeychainHousekeeping {
    static func run(servers: [HostConfig], serversLoadFailed: Bool, keyStore: SSHKeyStore) {
        KeychainHelper.tightenStoredItemsOnce()

        // iOS keeps the Keychain items of a deleted app, and an interrupted server setup leaves its own. An item
        // is deleted only when every place that could name it was read.
        guard !serversLoadFailed, !keyStore.loadFailed, DataMigration.isComplete,
            !DataContainer.hasStoreSetAside(beside: DataContainer.defaultStoreURL),
            let stored = KeychainHelper.storedIDs()
        else { return }
        let referenced = servers.flatMap { [$0.authMethod.keychainSecretID, $0.sudoKeychainID].compactMap { $0 } }
            + keyStore.keys.map(\.keychainID)
        let orphans = OrphanedSecretPolicy.orphans(
            among: stored, serverIDs: servers.map(\.id), referencedIDs: referenced)
        guard !orphans.isEmpty else { return }
        orphans.forEach { KeychainHelper.delete(id: $0) }
        Logger.store.notice("Deleted \(orphans.count) Keychain items that no server or key uses")
    }
}
