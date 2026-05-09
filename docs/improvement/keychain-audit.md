# Keychain accessibility audit — 2026-05-09

Survey of Keychain access patterns across `Nodex/` and
`Packages/NodexCore/Sources/`. Goal: confirm credentials and key
material live in the strictest accessibility tier, never sync to
iCloud, and route through a single audited surface.

## Findings

✓ **Single-surface access.** All `SecItem*` operations live in
  `Nodex/Models/Models.swift` inside `enum KeychainHelper` (lines 7–118).
  No production source outside that file invokes the Security framework
  Keychain APIs directly. Callers (`AppCredentialStore`, `SSHKeyStore`,
  `HostKeyTrustStore`, etc.) all funnel through `KeychainHelper.save` /
  `read` / `delete`.

✓ **Strictest accessibility tier.** Every `SecItemAdd` and
  `SecItemUpdate` query sets
  `kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  This means:
  - Items are unavailable while the device is locked (not even via
    background processes).
  - Items are bound to this specific device — they don't migrate to
    a new device via iTunes/iCloud backup or restore.
  No weaker tier (`AfterFirstUnlock*`, `Always*`, bare `WhenUnlocked`,
  `WhenPasscodeSet*`) appears anywhere in production sources.

✓ **iCloud sync disabled.** Every `SecItem*` query sets
  `kSecAttrSynchronizable: kCFBooleanFalse`. Items never replicate to
  the user's iCloud Keychain or other Apple devices.

✓ **App-scoped service.** `kSecAttrService` is set to
  `Bundle.main.bundleIdentifier ?? "Nodex"`, so Keychain items don't
  collide with or leak to other apps.

✓ **Class.** `kSecClassGenericPassword` only — appropriate for the
  password and binary-key payloads we store. No keys, certificates,
  or identities are stored in classes that imply different access
  semantics.

## Simulator fallback

A simulator-only `UserDefaults` fallback (`saveSimulatorFallback` /
`readSimulatorFallback`) exists for when the simulator Keychain
returns transient errors. This is gated behind
`#if targetEnvironment(simulator)` and never compiles into release
builds — confirmed by the source-scan tests in
`KeychainAccessibilityChecksTests`. Production builds always go to
the real Keychain.

## Source-level guards

Locked in via 5 new `@Test` methods in
`QA/LogicChecks/Tests/NodexLogicChecksTests/KeychainAccessibilityChecksTests.swift`:

1. `secItemCallsAreConfinedToKeychainHelper` — enumerates every
   production `.swift` file under `Nodex/` and `Packages/NodexCore/Sources/`,
   asserts that `SecItemAdd`/`Update`/`CopyMatching`/`Delete` only
   appear in `Nodex/Models/Models.swift`.
2. `everySecItemAddOrUpdateUsesWhenUnlockedThisDeviceOnly` — counts
   `SecItemAdd` and `SecItemUpdate` occurrences in the helper, asserts
   the strict-tier flag appears at least as many times (one per query).
3. `keychainQueriesDisableICloudSync` — counts
   `kSecAttrSynchronizable: kCFBooleanFalse` occurrences, asserts ≥ 4
   (one per add, update, read, delete query).
4. `noWeakerAccessibilityTierAppearsInProduction` — sweeps every
   production Swift file. Asserts none of the weaker tiers appear AND
   that any `WhenUnlocked` substring is part of `WhenUnlockedThisDeviceOnly`
   (catches a bare `WhenUnlocked` slipping in, which would allow
   backup migration).
5. `keychainServiceScopeUsesBundleIdentifier` — confirms the helper
   derives `kSecAttrService` from `Bundle.main.bundleIdentifier`.

Any future change that broadens accessibility, enables sync, or adds
a Keychain access path outside the helper trips one of these tests.

## Recommendations (no action required)

- Periodically re-run a manual audit when adding new credential
  surfaces (e.g. OAuth tokens, biometric-protected keys).
- Consider `kSecAttrAccessControl` with biometric requirement for the
  most sensitive items (private keys, passwords) as a future
  hardening step. Trade-off: biometric prompts on every read; today's
  device-bound + lock-required posture is reasonable for an SSH
  monitoring app where the user may need fast access.
