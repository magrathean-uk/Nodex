# Nodex Release Smoke Checklist

Run this checklist before TestFlight or App Store submission. Record the revision, build configuration, device or simulator, results, and skipped checks with blockers in the release record.

## Release proof interface

Local fast proof mirrors CI:

- Run every command below through Clean Development (`clean-development run --session session-only -- <command>`) on the maintainer's machine.
- Check `${NODEX_BUILD_ENV:-../build-env.sh}`; source it when present. See [CONTRIBUTING.md](../.github/CONTRIBUTING.md) for commands and cache requirements.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Build the `Nodex Dev` scheme with `Nodex/App/Resources/Products.storekit`.
- Keep `DerivedData`, `.build`, runtime logs, keys, provisioning profiles, and local plist overrides untracked.
- If the env helper is missing, use explicit build, package-cache, scratch, result-bundle, and archive paths on the approved development drive.

## Local build and fast checks

- Build the app target in Xcode for a current iOS simulator.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Confirm no SSH diagnostic output contains raw password, token, passphrase, private-key blocks, URL user-info credentials, HTTP cookie values, or AWS access-key IDs.

## First-run and onboarding

- Fresh simulator/device launch shows onboarding.
- Add a server using password auth.
- Add a server using imported key-data auth.
- Reject an unknown host-key prompt; connection must fail and no known-host row should be saved.
- Accept an unknown host-key prompt; connection should proceed and known-host state should persist.

## Connection and recovery

- Successful connect loads overview metrics.
- Manual refresh works from Overview, Network, Services, Docker, and Settings tabs.
- Network interface addresses remain readable after repeated fast refreshes; no ANSI control text appears in the IPv4/IPv6 fields.
- Disconnect/reconnect does not leave stale shell runners blocked.
- Simulated stale data is visibly different from live data.
- Host-key mismatch blocks connection and shows the mismatch alert.

## Sudo-required actions

- On four isolated Linux VMs, complete real iOS 27 simulator onboarding with explicit host-key trust. Record guest OS/version, SSH auth method, and each live test result separately.
- For each VM, restart a disposable `nodex-smoke.service` from the app and confirm the systemd `InvocationID` changes on the guest. A UI success chip alone is insufficient.
- Prime sudo with a valid password and confirm a sudo-required service/container action succeeds.
- Prime sudo with an invalid password and confirm failure copy is clear.
- Confirm surfaced command text never includes the sudo password.

- Confirm the Services list is populated on Fedora when systemctl JSON runs through the app's interactive PTY.

## Docker and premium gates

- Docker capability detection handles Docker, Podman, and missing runtime hosts.
- Premium-locked Docker actions show the paywall/lockout while core monitoring remains available.
- Premium-locked service actions do not block service status display.

## StoreKit sanity

- Product lookup succeeds against local StoreKit config.
- Purchase success sets active/trial entitlement state.
- Restore calls App Store sync and refreshes entitlement state.
- Dev unlock bypasses premium gates only in the intended build mode.

## Store assets

- Refresh screenshots only when UI or store-facing flows changed.
- `MarketingScreenshotTests` saves nine named PNG attachments in the test result
  bundle. Export them to the approved artifact drive with
  `xcrun xcresulttool export attachments --path <run.xcresult> --output-path <screenshots-directory> --filter '*.png'`.
- Re-check deployment target and release metadata before archiving.
- Build and export a signed Release archive before upload. Upload the verified build to App Store Connect, then confirm its version, build number, and processing state there. Upload does not imply submission for review.

## Regression guards

Each check is a test suite, source scan, or code-shape contract; treat any
failure as a blocker.

- NodexCore tests:
  - `CommandStatusParserTests`; `__NODEX_STATUS__` marker contract.
  - `CommandSafetyClampedTests`; `BoundedRemoteInt.clamped` and
    `TmuxSessionName.defaultName` round-trip safely.
  - `MetricPersistencePolicyTests`; `shouldPersist` interval/delta
    semantics + `HistoryDecimationPolicy` bucket boundaries.
  - `SSHConnectTimingLogicTests`; connect-phase timing aggregator
    (used when `NODEX_SSH_CONNECT_TIMING=1`).
- QA/LogicChecks suites:
  - `SSHRuntimePolicyLogicTests`; shell-runner reset + sudo-wrap
    formula; `-S`/`-A`/`--password` must never appear in wrapped
    output; auth/parse failures must never trip a reset.
  - `RedactionPropertyTests`; covered secret-shape redaction, including
    quoted values, URL user-info credentials, HTTP cookie headers, and AWS
    access-key IDs; each case remains idempotent and leak-free.
  - `KeychainAccessibilityChecksTests`; single-surface Keychain
    access in Models.swift, strict accessibility tier, iCloud-sync
    disabled, no weaker tier anywhere.
  - `AgentForwardingScopeChecksTests`; agent forwarding is dormant;
    zero `AgentServerHandler` instantiations or pipeline wiring.
  - `NIOSSHAlgorithmAllowlistTests`; vendored NIOSSH bundles only
    modern AEAD ciphers + elliptic-curve KEX. Tripwire on a vendored
    checkout bump that adds a weak scheme.
  - `SSHStatusMarkerCheckTests`; producer (`SSHDirectCommandRunner`)
    and consumer (`CommandStatusParser`) marker shape stay in sync.
- Code-shape invariants:
  - `MetricRecordData` retains
    `#Index<MetricRecordData>([\.serverId, \.timestamp], [\.timestamp])`
    so chart and eviction queries remain index-driven.
  - `MetricsStore.clearAllRecords` / `resetAll` / `saveRecords` use
    `context.delete(model:where:)`, not fetch + loop-delete (O(1)
    Swift-side memory on long histories).
  - Production sources keep zero `try!`, `as!`, or `!!` occurrences.

## Background alerts

- Check notification permission denial and per-server opt-in.
- Confirm phone-side probes and unavailable on-host facts produce the expected findings without weakening Keychain access.
- Check new findings, severity escalation, snooze, acknowledgement, recovery, and the per-server last-check display.
- Record real-device scheduling observations separately from policy tests. Background refresh has no guaranteed interval.
