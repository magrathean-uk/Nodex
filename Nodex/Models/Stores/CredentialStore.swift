import Foundation
import NodexCore

struct KeychainSecureStoreAdapter: SecureStoreAdapter {
    func save(id: String, data: Data) throws {
        try KeychainHelper.save(id: id, data: data)
    }

    func read(id: String) -> Data? {
        KeychainHelper.read(id: id)
    }

    func delete(id: String) {
        KeychainHelper.delete(id: id)
    }

    func deleteAll() {
        KeychainHelper.deleteAll()
    }
}

enum AppCredentialStore {
    static let live = CredentialStore(secureStore: KeychainSecureStoreAdapter())
}
