# Nodex Release Smoke Checklist

Run this lane before TestFlight or App Store submission when SSH, billing, onboarding, or navigation changed.

## Release proof interface

Local fast proof mirrors CI:

- Check `/Users/bolyki/dev/source/build-env.sh`; source it when present.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Build the `Nodex Dev` scheme with `Nodex/App/Resources/Products.storekit`.
- Keep `DerivedData`, `.build`, runtime logs, keys, provisioning profiles, and local plist overrides untracked.
- If the env helper is missing, do not invent replacement cache paths. Run the SwiftPM proof above and list the helper as a blocker for local Xcode cache parity.

## Local build and fast checks

- Build the app target in Xcode for a current iOS simulator.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Confirm no SSH diagnostic output contains raw password, token, passphrase, or private-key blocks.

## First-run and onboarding

- Fresh simulator/device launch shows onboarding.
- Add a server using password auth.
- Add a server using imported key-data auth.
- Reject an unknown host-key prompt; connection must fail and no known-host row should be saved.
- Accept an unknown host-key prompt; connection should proceed and known-host state should persist.

## Connection and recovery

- Successful connect loads overview metrics.
- Manual refresh works from Overview, Network, Services, Docker, and Settings tabs.
- Disconnect/reconnect does not leave stale shell runners blocked.
- Simulated stale data is visibly different from live data.
- Host-key mismatch blocks connection and shows the mismatch alert.

## Sudo-required actions

- Prime sudo with a valid password and confirm a sudo-required service/container action succeeds.
- Prime sudo with an invalid password and confirm failure copy is clear.
- Confirm surfaced command text never includes the sudo password.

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
- Re-check deployment target and release metadata before archiving.

## Regression guards (2026-05-09 polish loop)

The autonomous polish loop established sacred-rule guards and
functional-perf invariants. Each check is a test suite, source-scan,
or code-shape contract; treat any failure as a blocker.

- NodexCore tests:
  - `CommandStatusParserTests` — `__NODEX_STATUS__` marker contract.
  - `CommandSafetyClampedTests` — `BoundedRemoteInt.clamped` and
    `TmuxSessionName.defaultName` round-trip safely (post-`try!`-elimination).
  - `MetricPersistencePolicyTests` — `shouldPersist` interval/delta
    semantics + `HistoryDecimationPolicy` bucket boundaries.
  - `SSHConnectTimingLogicTests` — connect-phase timing aggregator
    (used when `NODEX_SSH_CONNECT_TIMING=1`).
- QA/LogicChecks suites:
  - `SSHRuntimePolicyLogicTests` — shell-runner reset + sudo-wrap
    formula; `-S`/`-A`/`--password` must NEVER appear in wrapped
    output; auth/parse failures must NEVER trip a reset.
  - `RedactionPropertyTests` — 27 secret-shape coverage; gap tripwires
    flag URL-embedded creds, Cookie headers, and AWS keys (these
    aren't redacted yet — when they are, the tripwires must update).
  - `KeychainAccessibilityChecksTests` — single-surface Keychain
    access in Models.swift, strict accessibility tier, iCloud-sync
    disabled, no weaker tier anywhere.
  - `AgentForwardingScopeChecksTests` — agent forwarding is dormant;
    zero `AgentServerHandler` instantiations or pipeline wiring.
  - `NIOSSHAlgorithmAllowlistTests` — vendored NIOSSH bundles only
    modern AEAD ciphers + elliptic-curve KEX. Tripwire on a vendored
    checkout bump that adds a weak scheme.
  - `SSHStatusMarkerCheckTests` — producer (`SSHDirectCommandRunner`)
    and consumer (`CommandStatusParser`) marker shape stay in sync.
- Code-shape invariants:
  - `MetricRecordData` retains
    `#Index<MetricRecordData>([\.serverId, \.timestamp], [\.timestamp])`
    — chart and eviction queries remain index-driven.
  - `MetricsStore.clearAllRecords` / `resetAll` / `saveRecords` use
    `context.delete(model:where:)`, not fetch + loop-delete (O(1)
    Swift-side memory on long histories).
  - Production sources have zero `try!` / `as!` / `!!` per the
    force-unwrap audit (`docs/improvement/force-unwrap-audit.md`).

Audit docs under `docs/improvement/` capture the rationale and the
gating UX for each guard. Consult them when touching the relevant
subsystem.
