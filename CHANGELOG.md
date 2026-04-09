# Changelog

## v2.0 — Faster Setup, Safer SSH, Better Daily Use (2026-04-09)

Major product pass for onboarding, connection trust, subscription flow, and day-to-day server management.

### What's New

- **Faster setup** — onboarding is cleaner, more flexible, and better at handling real server details before first connect.
- **Safer SSH trust flow** — host key handling is more reliable, with better persistence and clearer trust behavior.
- **Better subscription and paywall flow** — access gating and purchase state handling are more predictable across onboarding and app launch.
- **Stronger Docker and service workflows** — container and server-management paths are more robust in real-world environments.
- **Improved reconnect behavior** — connection state, helper logic, and startup flow are more resilient after interruptions.
- **Settings and auth fixes** — editing existing servers is safer, including legacy key-file setups.
- **Internal hardening** — release build path, SSH execution, and support logic were cleaned up for a more stable app.

## v1.5 — Hardening, Performance & Bug Fixes (2026-04-03)

Major reliability and architecture pass. Extracted core subsystems from AppViewModel, hardened SSH execution for cross-shell compatibility, and fixed Docker discovery on zsh servers.

### Bug Fixes

- **Fixed Docker on zsh servers** — PTY sentinel wrapper used `status=$?` which is a read-only built-in in zsh. Renamed to `_ns`, fixing Docker and all PTY commands on servers with zsh as login shell.
- **Loading screen on app launch** — the initial sync overlay with progress bar now shows during auto-connect, not just during first-time onboarding.
- **ModelContainer crash fix** — replaced `preconditionFailure` with a three-stage fallback (in-place → migration → fresh store) so the app never crashes on schema changes.
- **Error visibility** — replaced ~10 critical `try?` with `do-catch` + `os.Logger` across SSH, persistence, and metrics paths.
- **Background activity lifecycle** — switched from `Task.detached` to GCD for reliable background session keep-alive.

### Performance

- **O(1) CSV export** — switched from O(n²) string concatenation to single-pass `[UInt8]` buffer with async file I/O.
- **SSH output limits** — 10 MB cap on SSH output prevents memory exhaustion from runaway commands.
- **ActiveConnection cleanup** — SSH channels are closed on deinit to prevent connection leaks.

### Architecture

- **Extracted PollingService** — owns delta-state, timing, and poll lifecycle. `AppViewModel` delegates instead of orchestrating directly.
- **Extracted ServerPersistenceStore** — owns server CRUD, SwiftData/UserDefaults persistence, decoupled from the view model.
- **Zero UIKit** — eliminated all UIKit dependencies; pure SwiftUI throughout.
- **Dead code cleanup** — removed `DesignSystem.swift.bak` and unused `formatBytesTotal`.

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
- **Fixed seed/public-IP task ownership** — tasks now capture `hostConfig` at start and guard against server switches mid-execution. (NDX-05)
- **Fixed background expiry** — background session expiry no longer marks as manual disconnect, preserving reconnect eligibility. (NDX-06)
- **Fixed network tab auto-start** — the Network tab no longer starts live streaming automatically; respects the manual Start/Stop UI. (NDX-07)
- **Removed unsafe URL force unwraps** in PaywallView.

### Improvements

- Parameterized seed and prime functions to accept explicit config for server-switch safety.
- `AuthMethod.diagnosticDescription` provides safe logging without exposing secrets.
- `MetricsStore` task lifecycle improved with cancellation and defer cleanup.

## v1.1.0 — Docker Manager & Auto-Reconnect (2026-03-30)

- Docker/Podman container listing, status display, and actions (start, stop, restart, remove).
- Alerts-in-overview with severity badges.
- Auto-reconnect with exponential backoff and jitter.
- iOS 26 glass design system.

## v1.0.1

- Fixed a brief flash of the subscription screen when opening the app with an active subscription.

## v0.9

- Initial release with SSH monitoring, services, alerts, history, and subscription flow.
