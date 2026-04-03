# Changelog

## v1.2.0 — Codebase Audit Merge (2026-04-03)

Wholesale merge of 22 improved Swift files from a comprehensive codebase audit. 22 findings investigated, 18 improvements implemented.

### Security

- **Encrypted SSH private key support** — full passphrase handling pipeline across onboarding, server settings, SSH key library, and the SSH executor. Passphrases stored as separate Keychain companion entries. (NDX-01)
- **Redacted SSH diagnostic logging** — removed `NSLog` calls, stripped file paths, keychain IDs, and authorized_keys content from logs. (NDX-08)
- **Sanitized CSV export filenames** — server names are now cleaned before use as file names. (NDX-10)
- **SSH key library cleanup on app reset** — key metadata is now removed alongside other app data. (NDX-11)
- **Host deletion cleanup** — deleting a server now removes its metrics history, keychain entries, and known host records. (NDX-12)

### Bug Fixes

- **Fixed metrics/history deletion** — clear and reset flows now delete persisted `MetricRecordData` rows from SwiftData and rewrite the UserDefaults fallback store. (NDX-02)
- **Fixed Docker capability persistence** — sudo/podman flags are no longer lost when saving capabilities. (NDX-03)
- **Normalized host-key fingerprints** — `normalizeSSHFingerprint()` strips `SHA256:` prefix and trailing padding; applied consistently across trust store, executor, and onboarding. (NDX-04)
- **Fixed seed/public-IP task ownership** — tasks now capture `hostConfig` at start and guard against server switches mid-execution (`guard selectedServerID == target.id`). (NDX-05)
- **Fixed background expiry** — background session expiry no longer sets `isManuallyDisconnected`, preserving reconnect eligibility. (NDX-06)
- **Fixed network tab auto-start** — the Network tab no longer starts live streaming automatically; respects the manual Start/Stop UI. (NDX-07)
- **Fixed reconnectWithBackoff** — added missing `let target = hostConfig` capture that the audit overlooked.
- **Removed unsafe URL force unwraps** in PaywallView.

### Improvements

- Parameterized `seedInitialSnapshotIfNeeded(for:)`, `seedServicesIfNeeded(for:)`, `seedPublicIPIfNeeded(for:)`, and `primeConnection(for:)` to accept explicit config.
- `disconnect(markManual:preservePrefetch:)` now supports graceful reconnection scenarios.
- `AuthMethod.diagnosticDescription` provides safe, user-friendly logging without exposing secrets.
- `KeychainHelper.save(id:string:)` and `readString(id:)` convenience methods for string-based keychain storage.
- `KeychainID.passphraseCompanion(for:)`, `sshKeyPassphrase(for:)`, and `authPassphrase(for:)` centralize passphrase ID generation.
- `MetricsStore` task lifecycle improved with cancellation, defer cleanup, and fallback store rewriting.

### Known Limitations (from audit)

- No automated test suite exists (NDX-14).
- SwiftData schema does not yet use `VersionedSchema` for production migrations (NDX-15).
- `AppViewModel` remains a large central orchestrator (NDX-17).
- Simulator keychain fallback uses UserDefaults with `nodex.keychain.simulator.` prefix (NDX-16).

## v1.0.1

- Fixed a brief flash of the subscription screen when opening the app with an active subscription.

## v0.9

- Added project-level documentation for onboarding, monitoring, SSH architecture, and persistence.
- Added a dedicated feature inventory grouped by monitoring, operations, alerts, data, and security.
- Documented build/run prerequisites and Linux host requirements.

