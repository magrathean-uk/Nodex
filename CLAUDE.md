# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Nodex is a SwiftUI iOS app for agentless SSH monitoring of Linux servers. Swift 6, SwiftPM, no XcodeGen.

## Build and test

Check `/Users/bolyki/dev/source/build-env.sh` before Xcode or SwiftPM work. Source it when present; it exports `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` so xcodebuild and SwiftPM share caches with the rest of the dev tree. If it is absent, run the CI-discoverable SwiftPM checks directly when enough and report the missing env helper if Xcode cache variables are needed.

```bash
# Fast logic tests (mirrors CI; run these first when iterating)
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

App build requires the env helper for local cache paths:

```bash
source /Users/bolyki/dev/source/build-env.sh

# 'Nodex Dev' is the StoreKit-enabled dev build, 'Nodex' is release-shape
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

UI tests, only when a UI flow actually changed:

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

Single test filter: `swift test --package-path QA/LogicChecks --filter <regex>` (matches against test identifiers).

CI (`.github/workflows/fast-checks.yml`) runs the two `swift test` commands plus a `Nodex Dev` xcodebuild, and grep-asserts both schemes still reference `Nodex/App/Resources/Products.storekit`. It also fails the build if `DerivedData/`, `.build/`, `.mobileprovision`, `.p12`, `.key`, or `.log` files appear in `git ls-files`.

No standalone lint, format, or typecheck command is configured. Use SwiftPM tests and Xcode builds as the compiler/typecheck gate. Do not invent SwiftLint or swift-format steps without adding repo config first.

## Architecture

### Layered separation (enforced)

SSH transport, credential storage, and host-key trust must not import or be imported by SwiftUI views.

- `Packages/NodexCore/` — pure Swift policy/logic with no Foundation networking, SwiftUI, or SwiftData. Host-key trust rules, redaction, polling cadence, command safety, paywall policy, subscription policy, etc. Both `QA/LogicChecks` and the app depend on it. Anything unit-testable without an iOS runtime belongs here.
- `Nodex/Services/SSH/Client/` — NIOSSH connection lifecycle. `RealSSHExecutor.swift` owns the public surface; the rest are focused helpers (auth coordinator, host-key verifier, error mapper, direct command runner, key-material parser, runtime policy, timeout, diagnostic log).
- `Nodex/Services/SSH/{Encryption,PTY,Agent,Parsers}/` — OpenSSH key parsing + bcrypt KDF (`CBcrypt` is a C target), PTY shell session, agent forwarding handler, output parsers.
- `Nodex/Services/Subscription/` — StoreKit 2 entitlement state.
- `Nodex/Models/Data/` owns the SwiftData container + migration. `Nodex/Models/Stores/` holds SwiftData-backed stores (servers, credentials, known hosts, metrics, encrypted SSH keys, settings).
- `Nodex/App/` — `NodexApp` → `ContentGate` (decides onboarding vs main vs paywall) → `RootTabShell`. `AppViewModel` is split across `AppViewModel+{Connection,Polling,Docker,Services,Demo,Helpers}.swift`. `PollingService` and `FeaturePollScheduler` drive cadence.
- `Nodex/UI/` — navigation, onboarding, dashboards, settings screens. `Nodex/Core/` — design system, formatters, shared utils.
- `NodexWidgets/` + `NodexAppIntents.swift` — the widget extension and Shortcuts never touch SSH. The app writes server/service/container snapshots to app-group UserDefaults (`group.com.magrathean.nodexApp`) via `Nodex/App/NodexSystemSurfaceStore.swift`; widgets and intents only read those.
- Background alerting (`docs/BACKGROUND_ALERTING.md`) — a `BGAppRefreshTask` cycle probes opted-in servers and posts local notifications. Phone-side probes (`Nodex/Services/Monitoring/ExternalProbe.swift`) are credential-free and work while locked; on-host rules run over SSH only when the device is unlocked, because the Keychain tier stays `WhenUnlockedThisDeviceOnly` — never weaken it for this feature. Policy brains live in NodexCore `BackgroundAlertingPolicy.swift`.

### SSH pipeline invariants

Documented in full at `docs/SSH_COMMAND_PIPELINE.md`. The non-negotiable parts:

- Host-key verification fires *before* SSH auth completes — `HostKeyVerifier` is installed on `NIOSSHHandler` ahead of `UserAuthSuccessEvent`. Unknown keys require explicit user trust (persisted to SwiftData via `HostKeyTrustStore`); mismatches block the connection.
- Sudo runs as `sudo -n sh -c '<escaped cmd>'` only after a separate `primeSudoTicket` PTY interaction. Passwords never appear in command text, SwiftData, or diagnostic logs — `SSHDiagnostic` redaction is the gate.
- Status-bearing commands carry a `__NODEX_STATUS__` marker so direct-fallback channels can parse exit status.
- Shell-runner reset is reserved for timeout / broken-shell / channel-corruption signals; auth and parse failures do not retry silently.

### Test surfaces

- `Packages/NodexCore/Tests/NodexCoreTests/` — policy/logic units.
- `QA/LogicChecks/Tests/NodexLogicChecksTests/` — cross-cutting regressions that depend on `NodexCore`. New logic regressions go here, not in the iOS test target.
- `NodexUITests/` — UI flows on the `Nodex Dev` scheme. Use only when a UI flow changed.

Gotcha: several LogicChecks tests are *source-scan* tests — via `SourceHarness.swift` they read (and some `swiftc`-compile) app source files under `Nodex/` by repo-relative path to lock in invariants (Keychain accessibility tiers, agent forwarding staying dormant, NIOSSH algorithm allowlist, redaction patterns, `__NODEX_STATUS__` marker shape). Renaming or moving app files can therefore fail `swift test --package-path QA/LogicChecks` even though nothing imports the app target — update the scan paths alongside the move, and expect these tests to fire when you deliberately change a guarded invariant.

## Conventions

- Inspect `git status --short` before editing. The tree is often dirty; do not revert user changes.
- `Packages/swift-nio-ssh/` is a vendored SwiftPM checkout that is gitignored — treat as derived; do not edit.
- Both shared schemes must keep pointing at `Nodex/App/Resources/Products.storekit`. CI guards this.
- No external telemetry. Do not add Sentry, crash reporters, or analytics SDKs — diagnostics stay local (per `AGENTS.md`).
- `NODEX_SUBSCRIPTION_PRODUCT_IDS` env var overrides StoreKit product IDs locally.
- Release smoke lane lives at `QA/ReleaseSmokeChecklist.md` — run it before TestFlight when SSH, billing, onboarding, or navigation changed.
- `docs/improvement/` holds past audit docs (keychain, agent forwarding, NIOSSH algorithms, dead code, dependencies, force unwraps) — check there before re-auditing; many findings are already locked in by LogicChecks source-scan tests.

## Agent done criteria

- App behavior stayed unchanged unless the task explicitly asked for code behavior changes.
- The narrowest relevant tests/checks ran, or the blocker is named.
- Docs list any missing local helper, missing command, or unverified assumption.
- Secrets, logs, signing files, generated Xcode state, and generated SwiftPM state remain out of the repo.
