import Foundation
import Testing

@testable import NodexCore

struct OrphanedSecretPolicyTests {
    private let server = UUID()
    private let key = UUID()
    private let gone = UUID()

    private func orphans(_ stored: [String], referenced: [String] = []) -> [String] {
        OrphanedSecretPolicy.orphans(among: stored, serverIDs: [server], referencedIDs: referenced)
    }

    @Test
    func keepsEverythingASavedServerOrKeyCanReach() {
        let keyID = CredentialIdentifiers.sshKey(for: key)
        let kept = [
            CredentialIdentifiers.auth(for: server),
            CredentialIdentifiers.alternateAuth(for: server),
            CredentialIdentifiers.sudo(for: server),
            CredentialIdentifiers.authPassphrase(for: server),
            CredentialIdentifiers.passphraseCompanion(for: CredentialIdentifiers.alternateAuth(for: server)),
            keyID,
            CredentialIdentifiers.sshKeyPassphrase(for: key),
        ]
        #expect(orphans(kept, referenced: [keyID]).isEmpty)
    }

    /// Rows of older versions name their items differently, even with a plain UUID.
    @Test
    func keepsAnItemThatARowNamesByAnOldID() {
        let old = UUID().uuidString
        let stored = [old, CredentialIdentifiers.passphraseCompanion(for: old)]
        #expect(orphans(stored, referenced: [old]).isEmpty)
        #expect(orphans(stored) == stored)
    }

    @Test
    func findsWhatDeletedRowsAndInterruptedTestsLeftBehind() {
        let left = [
            CredentialIdentifiers.auth(for: gone),
            CredentialIdentifiers.alternateAuth(for: gone),
            CredentialIdentifiers.sudo(for: gone),
            CredentialIdentifiers.authPassphrase(for: gone),
            CredentialIdentifiers.sshKey(for: gone),
            CredentialIdentifiers.sshKeyPassphrase(for: gone),
            UUID().uuidString,
        ]
        #expect(orphans(left + [CredentialIdentifiers.auth(for: server)]) == left)
    }

    @Test
    func leavesNamesAloneThatThisAppDoesNotUse() {
        #expect(orphans(["another-tool", "auth-", "passphrase-", "auth-not-a-uuid", ""]).isEmpty)
    }
}
