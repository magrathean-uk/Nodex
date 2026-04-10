# Codex review summary

Implemented the remaining review-plan items on `codex/impl-2026-04-09`.

## Security fixes

- Removed embedded private-key material from UI test sources. Tests now load a synthetic fixture from `NODEX_UI_TEST_KEY_TEXT` or `NODEX_UI_TEST_KEY_PATH`.
- Hardened Docker command generation in `SSHCommands.swift`:
  - allowlist Docker actions
  - reject tainted container identifiers
  - clamp log tail line counts
- Added passphrase lookup for legacy `.keyFile` auth via `KeychainID.authPassphrase(for:)`.
- Tightened simulator secret fallback:
  - UI tests use in-memory fallback only
  - developer simulator fallback still uses `UserDefaults`
  - warning text now documents plaintext risk

## Tests added

- QA logic tests for Docker command policy
- QA logic tests for host-key normalization and migration
- QA source tests for Docker shell hardening
- QA source tests for simulator fallback behavior
- QA source tests for live SSH fixture loading
- QA repository guard that blocks committed OpenSSH private keys

## Verification

- `swift test` in `QA/LogicChecks`: passed
- `xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build-for-testing`: passed
- `xcodebuild ... test-without-building -only-testing:NodexUITests/NodexUITests/testDemoModeShowsMainTabs -only-testing:NodexUITests/NodexUITests/testOnboardingSaveForLaterRoutesToSettings`: one passed, one failed

## Residual risk

- `testDemoModeShowsMainTabs` still fails in the current simulator run because `onboarding.tryDemo` is not exposed to XCTest at runtime, even though the identifier exists in source. That UI-test drift is outside the review-plan changes above.
