# NIOSSH algorithm-allowlist audit (E1) — 2026-05-09

## Posture

Nodex inherits NIOSSH 2.x's tight, modern-only default algorithm sets.
**No legacy ciphers, no legacy MAC schemes, no legacy KEX algorithms
are accepted.** The configuration is the safest the upstream library
permits without writing custom transport-protection or KEX modules.

## Inherited defaults

`SSHClientConfiguration` exposes two algorithm-allowlist fields, both
defaulted to NIOSSH-bundled lists:

### Transport protection (cipher + MAC, AEAD-only)

`SSHConnectionStateMachine.bundledTransportProtectionSchemes`:

| Scheme                                    | RFC name                       |
|-------------------------------------------|--------------------------------|
| `AES256GCMOpenSSHTransportProtection`     | `aes256-gcm@openssh.com`       |
| `AES128GCMOpenSSHTransportProtection`     | `aes128-gcm@openssh.com`       |

NIOSSH 2.x **only ships AEAD ciphers**. There is no separate MAC
configuration because GCM authenticates the ciphertext directly. As a
result, weak MACs (`hmac-md5*`, `hmac-sha1*`) are physically absent
from the protocol layer — they cannot be negotiated.

Notably *not* in the bundled set:
- `chacha20-poly1305@openssh.com` (NIOSSH 2.x decision)
- Any CBC / RC4 / 3DES cipher
- Any non-ETM HMAC variant

### Key exchange (elliptic-curve-only)

`SSHKeyExchangeStateMachine.bundledKeyExchangeImplementations`:

| Type                                                  | RFC name                  |
|-------------------------------------------------------|---------------------------|
| `EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>` | `curve25519-sha256` |
| `EllipticCurveKeyExchange<P384.KeyAgreement.PrivateKey>`       | `ecdh-sha2-nistp384` |
| `EllipticCurveKeyExchange<P256.KeyAgreement.PrivateKey>`       | `ecdh-sha2-nistp256` |
| `EllipticCurveKeyExchange<P521.KeyAgreement.PrivateKey>`       | `ecdh-sha2-nistp521` |

Legacy Diffie-Hellman group exchanges (`diffie-hellman-group1-sha1`,
`diffie-hellman-group14-sha1`, `diffie-hellman-group-exchange-sha1`)
and RSA-based KEX are **physically absent**.

## Why we don't override

NIOSSH's bundled lists are **internal types**:

```swift
final class AES256GCMOpenSSHTransportProtection: AESGCMTransportProtection {
//^^^^^^---- not public; cannot be referenced from outside NIOSSH
```

To set an explicit allowlist, the app target would need access to
these types. Since they're internal, the only way to override is to
either (a) supply our own conforming types — which means
re-implementing the cryptography, an unacceptable risk — or (b) pass
an empty list, which would break SSH entirely.

The only safe path is to **inherit the bundled defaults** by
constructing `SSHClientConfiguration(userAuthDelegate:serverAuthDelegate:)`
without touching the allowlist fields. That's what
`RealSSHExecutor.swift:517–522` does today.

## Source-level guards (E1 commit)

Three `@Test` methods in
`QA/LogicChecks/Tests/NodexLogicChecksTests/NIOSSHAlgorithmAllowlistTests.swift`
lock in the inherited posture:

1. `nioshhBundledTransportProtectionIsAEADOnly` — slices out the
   `bundledTransportProtectionSchemes` literal in the vendored
   NIOSSH source; asserts AES-GCM 256/128 are present AND none of
   `CBC`, `RC4`, `TripleDES`, `Plain`, `NULL`, `HMACSHA1`, `HMACMD5`
   appear.
2. `nioshhBundledKeyExchangeIsEllipticCurveOnly` — slices out the
   `bundledKeyExchangeImplementations` literal; asserts Curve25519
   + NIST P-256/384/521 are present AND none of `DiffieHellman`,
   `DHGroup1`, `DHGroup14`, `SHA1KeyExchange`, `RSAKeyExchange`
   appear.
3. `realSSHExecutorDoesNotOverrideAlgorithmAllowlists` — asserts
   `RealSSHExecutor.swift` does not contain
   `.transportProtectionSchemes =` /
   `transportProtectionSchemes:` /
   `.keyExchangeAlgorithms =` /
   `keyExchangeAlgorithms:` patterns. If a future change starts
   overriding either field, this test fails immediately.

## Future hardening considerations

If/when the user wants tighter-than-bundled (e.g. accept *only*
Curve25519 KEX, drop ECDSA P-curves):

1. NIOSSH must first expose its `EllipticCurveKeyExchange` types as
   `public`. File an upstream PR.
2. Once public, set `config.keyExchangeAlgorithms = [...]` explicitly.
3. Update the `realSSHExecutorDoesNotOverrideAlgorithmAllowlists`
   test to permit the documented override and document the chosen
   set in this file.

Until upstream exposes those types, "inherit bundled defaults" is the
strongest posture available.

## NIOSSH version note

This audit is against the NIOSSH version vendored at
`Packages/swift-nio-ssh/`. When that pin moves (sacred rule G4
dependency-audit territory), re-run `swift test --filter
NIOSSHAlgorithmAllowlistTests` to confirm the new version still
ships modern-only defaults.
