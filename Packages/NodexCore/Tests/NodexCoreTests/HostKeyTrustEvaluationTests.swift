import XCTest

@testable import NodexCore

/// Sacred-rule guards for `HostKeyTrustLogic.evaluate` — the function
/// that decides whether an incoming SSH host-key presentation matches
/// a previously trusted record (`.trusted`), differs from a known
/// record (`.mismatch` — the MITM signal), or has never been seen
/// (`.promptRequired`).
///
/// Per `docs/SSH_COMMAND_PIPELINE.md:11-12`: "HostKeyVerifier checks
/// SwiftData-backed known hosts. Matching keys are marked seen,
/// mismatches report a blocking alert, and unknown keys request
/// explicit user trust." Each branch of `evaluate` is exercised here.
final class HostKeyTrustEvaluationTests: XCTestCase {
    private let baseHost = "example.com"
    private let basePort = 22
    private let baseUser = "root"
    private let baseFingerprint = "SHA256:abcdef0123456789"
    private let baseKeyType = "ssh-ed25519"

    private func record(
        fingerprint: String? = nil,
        keyType: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        username: String? = nil,
        lastSeenAt: Date = Date(timeIntervalSince1970: 1_000_000)
    ) -> KnownHostRecordSnapshot {
        let h = host ?? baseHost
        let p = port ?? basePort
        return KnownHostRecordSnapshot(
            key: HostKeyTrustLogic.makeKey(host: h, port: p),
            host: h.lowercased(),
            port: p,
            username: (username ?? baseUser).lowercased(),
            keyType: keyType ?? baseKeyType,
            fingerprint: HostKeyTrustLogic.normalizeFingerprint(fingerprint ?? baseFingerprint),
            publicKey: "",
            lastSeenAt: lastSeenAt
        )
    }

    // MARK: - .promptRequired (first encounter)

    func testEmptyRecordsReturnsPromptRequired() {
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: baseFingerprint,
            records: []
        )
        XCTAssertEqual(result, .promptRequired)
    }

    func testRecordsForDifferentHostReturnsPromptRequired() {
        // We have records, but for a different host — counts as "never seen
        // this host" and must prompt.
        let result = HostKeyTrustLogic.evaluate(
            host: "elsewhere.com",
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: baseFingerprint,
            records: [record()]
        )
        XCTAssertEqual(result, .promptRequired)
    }

    // MARK: - .trusted (matching key)

    func testMatchingFingerprintAndKeyTypeReturnsTrusted() {
        let stored = record()
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: baseFingerprint,
            records: [stored]
        )
        guard case .trusted(let snap) = result else {
            XCTFail("expected .trusted, got \(result)")
            return
        }
        XCTAssertEqual(snap.fingerprint, baseFingerprint)
        XCTAssertEqual(snap.keyType, baseKeyType)
    }

    func testFingerprintWithTrailingEqualsNormalizesToMatch() {
        // Stored without `=`, presented with `=` (or vice versa) — both
        // forms must match after normalization.
        let stored = record(fingerprint: "SHA256:fingerwithequals")
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: "SHA256:fingerwithequals===",
            records: [stored]
        )
        guard case .trusted = result else {
            XCTFail("expected .trusted after normalization, got \(result)")
            return
        }
    }

    // MARK: - .mismatch (THE security-critical case)

    /// Sacred rule guard: a different fingerprint for a known host MUST
    /// return `.mismatch`. This is the MITM detector — if it ever
    /// returned `.trusted`, the user could be silently impersonated.
    func testDifferentFingerprintReturnsMismatch() {
        let stored = record(fingerprint: "SHA256:original")
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: "SHA256:DIFFERENT",
            records: [stored]
        )
        guard case .mismatch(let snap) = result else {
            XCTFail("expected .mismatch (MITM signal), got \(result)")
            return
        }
        // The mismatch returns the STORED record (so UI can surface the
        // expected fingerprint); presented value lives on the call site.
        XCTAssertEqual(snap.fingerprint, "SHA256:original")
    }

    /// Algorithm flip is also a mismatch — even if the new algorithm is
    /// modern, swapping ssh-rsa → ssh-ed25519 silently would be a
    /// downgrade-attack vector. Block it.
    func testDifferentKeyTypeReturnsMismatch() {
        let stored = record(keyType: "ssh-ed25519")
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: "ssh-rsa",
            presentedFingerprint: baseFingerprint,
            records: [stored]
        )
        XCTAssertEqual(
            result,
            .mismatch(stored),
            "key-type change must be a mismatch even if fingerprint matches"
        )
    }

    // MARK: - Host normalization

    func testHostMatchingIsCaseInsensitive() {
        // The user typed `Example.COM`; stored as `example.com`.
        let stored = record(host: "example.com")
        let result = HostKeyTrustLogic.evaluate(
            host: "Example.COM",
            port: basePort,
            username: "ROOT",  // username also lowercased
            presentedKeyType: baseKeyType,
            presentedFingerprint: baseFingerprint,
            records: [stored]
        )
        guard case .trusted = result else {
            XCTFail("expected case-insensitive host/user match, got \(result)")
            return
        }
    }

    // MARK: - Legacy-key fallback

    func testLegacyKeyRecordIsFoundViaResolveRecord() {
        // Old records may have key shape "host|port|user". The lookup
        // must find them when the new "host|port" exact match misses.
        let legacyKey = HostKeyTrustLogic.makeLegacyKey(
            host: baseHost,
            port: basePort,
            username: baseUser
        )
        let legacy = KnownHostRecordSnapshot(
            key: legacyKey,
            host: baseHost,
            port: basePort,
            username: baseUser,
            keyType: baseKeyType,
            fingerprint: baseFingerprint,
            publicKey: "",
            lastSeenAt: Date(timeIntervalSince1970: 1_000_000)
        )
        let result = HostKeyTrustLogic.evaluate(
            host: baseHost,
            port: basePort,
            username: baseUser,
            presentedKeyType: baseKeyType,
            presentedFingerprint: baseFingerprint,
            records: [legacy]
        )
        guard case .trusted = result else {
            XCTFail("legacy-key record should resolve, got \(result)")
            return
        }
    }

    // MARK: - normalizeFingerprint shape

    func testNormalizeFingerprintStripsTrailingEquals() {
        XCTAssertEqual(
            HostKeyTrustLogic.normalizeFingerprint("SHA256:abc==="),
            "SHA256:abc"
        )
    }

    func testNormalizeFingerprintTrimsWhitespace() {
        XCTAssertEqual(
            HostKeyTrustLogic.normalizeFingerprint("  SHA256:abc  "),
            "SHA256:abc"
        )
    }

    func testNormalizeFingerprintLeavesNonSHA256Untouched() {
        // MD5 fingerprints (hypothetical legacy form) shouldn't be mangled.
        XCTAssertEqual(
            HostKeyTrustLogic.normalizeFingerprint("MD5:aa:bb:cc"),
            "MD5:aa:bb:cc"
        )
    }
}
