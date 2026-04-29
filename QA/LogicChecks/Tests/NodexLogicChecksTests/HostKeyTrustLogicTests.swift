import Foundation
import Testing
@testable import NodexLogicChecks

struct HostKeyTrustLogicTests {
    @Test
    func normalizeFingerprintTrimsWhitespaceAndPadding() {
        #expect(
            HostKeyTrustLogic.normalizeFingerprint("  SHA256:abc123=== \n")
                == "SHA256:abc123"
        )
    }

    @Test
    func nonSha256FingerprintPassesThrough() {
        #expect(HostKeyTrustLogic.normalizeFingerprint("md5:aa:bb") == "md5:aa:bb")
    }

    @Test
    func migratesLegacyRecordKeyForMatchingUser() {
        let legacy = KnownHostRecordSnapshot(
            key: "example.com|22|alice",
            host: "Example.com",
            port: 22,
            username: "ALICE",
            fingerprint: "SHA256:legacy===",
            lastSeenAt: Date(timeIntervalSince1970: 10)
        )

        let resolved = HostKeyTrustLogic.resolveRecord(
            host: "example.com",
            port: 22,
            username: "alice",
            records: [legacy]
        )

        #expect(resolved?.key == "example.com|22")
        #expect(resolved?.host == "example.com")
        #expect(resolved?.username == "alice")
        #expect(resolved?.fingerprint == "SHA256:legacy")
    }

    @Test
    func collapsesDuplicateHostPortRecordsToMostRecentEntry() {
        let older = KnownHostRecordSnapshot(
            key: "dup.example.com|22|bob",
            host: "dup.example.com",
            port: 22,
            username: "bob",
            fingerprint: "SHA256:old===",
            lastSeenAt: Date(timeIntervalSince1970: 10)
        )
        let newer = KnownHostRecordSnapshot(
            key: "dup.example.com|22|carol",
            host: "dup.example.com",
            port: 22,
            username: "carol",
            fingerprint: "SHA256:new===",
            lastSeenAt: Date(timeIntervalSince1970: 20)
        )

        let resolved = HostKeyTrustLogic.resolveRecord(
            host: "dup.example.com",
            port: 22,
            username: "carol",
            records: [older, newer]
        )

        #expect(resolved?.key == "dup.example.com|22")
        #expect(resolved?.username == "carol")
        #expect(resolved?.fingerprint == "SHA256:new")
    }

    @Test
    func matchingKnownRecordTrustsPresentedKey() {
        let record = KnownHostRecordSnapshot(
            key: "example.com|22",
            host: "example.com",
            port: 22,
            username: "alice",
            keyType: "ssh-ed25519",
            fingerprint: "SHA256:known",
            lastSeenAt: Date(timeIntervalSince1970: 10)
        )

        let result = HostKeyTrustLogic.evaluate(
            host: "Example.com",
            port: 22,
            username: "Alice",
            presentedKeyType: "ssh-ed25519",
            presentedFingerprint: "SHA256:known===",
            records: [record]
        )

        #expect(result == .trusted(record))
    }

    @Test
    func keyTypeChangeIsMismatchEvenWhenFingerprintMatches() {
        let record = KnownHostRecordSnapshot(
            key: "example.com|22",
            host: "example.com",
            port: 22,
            username: "alice",
            keyType: "ssh-ed25519",
            fingerprint: "SHA256:known",
            lastSeenAt: Date(timeIntervalSince1970: 10)
        )

        let result = HostKeyTrustLogic.evaluate(
            host: "example.com",
            port: 22,
            username: "alice",
            presentedKeyType: "ecdsa-sha2-nistp256",
            presentedFingerprint: "SHA256:known",
            records: [record]
        )

        #expect(result == .mismatch(record))
    }

    @Test
    func unknownRecordRequiresPrompt() {
        let result = HostKeyTrustLogic.evaluate(
            host: "new.example.com",
            port: 22,
            username: "alice",
            presentedKeyType: "ssh-ed25519",
            presentedFingerprint: "SHA256:new",
            records: []
        )

        #expect(result == .promptRequired)
    }
}
