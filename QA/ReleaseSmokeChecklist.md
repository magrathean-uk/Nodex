# Nodex Release Smoke Checklist

Run this checklist before App Store submission. Record the revision, build configuration, device or simulator, results, and skipped checks with blockers in the release record.

`<version>` below is the `MARKETING_VERSION` in `Nodex.xcodeproj`. Validate the matching
directory under [`marketing/app-store`](../marketing/app-store) and keep the metadata of
earlier releases unchanged.

## Release proof interface

Local fast proof (GitHub runs only the code scanning; `QA/fast-checks.sh` runs the guards and all eight SwiftPM suites):

- See [CONTRIBUTING.md](../.github/CONTRIBUTING.md) for the build commands, and use four compiler jobs.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Run `swift test --package-path QA/SSHRuntimeChecks`.
- Build the `Nodex Dev` scheme; the shared schemes have no StoreKit configuration.
- Keep `DerivedData`, `.build`, runtime logs, keys, provisioning profiles, and local plist overrides untracked.
- Keep result bundles and archives outside the repository.

## Local build and fast checks

- Build the app target in Xcode for a current iOS simulator.
- Run `swift test --package-path Packages/NodexCore`.
- Run `swift test --package-path QA/LogicChecks`.
- Run `swift test --package-path QA/SSHRuntimeChecks`.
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

## Free features and remote-operation safety

- Docker capability detection handles Docker, Podman, and missing runtime hosts.
- On a clean install and an upgrade, container actions, service actions, and CSV history export are available without purchase prompts.
- Destructive container, service, power, and history operations retain their confirmation steps and stay bound to the selected server.
- Operations remain unavailable when the target server lacks the required capability or connection.

## Store assets

- Refresh screenshots only when UI or store-facing flows changed.
- `MarketingScreenshotTests` saves nine named PNG attachments in the test result
  bundle. Export them to a folder outside the repository with
  `xcrun xcresulttool export attachments --path <run.xcresult> --output-path <screenshots-directory> --filter '*.png'`.
- Track only the framed images that `README.md` shows, in `artifacts/screenshots`; captures, upload sets and preview videos stay outside the repository.
- Re-check deployment target and release metadata before archiving.
- Run `asc metadata validate --dir marketing/app-store/<version>/metadata`. Check the description, “What's New,” and support, marketing, and privacy URLs before applying metadata in ASC.
- Build and export a signed Release archive before upload. Upload the verified build to App Store Connect, then confirm its version, build number, and processing state there. Upload does not imply submission for review.

## Regression guards

Each check is a test suite, source scan, or code-shape contract; treat any
failure as a blocker.

- NodexCore tests:
  - `CommandStatusParserTests`; `__NODEX_STATUS__` marker contract.
  - `CommandSafetyClampedTests`; `BoundedRemoteInt.clamped` and
    `TmuxSessionName.defaultName` round-trip safely.
  - `MetricPersistencePolicyTests`; `shouldPersist` interval/delta
    semantics.
  - `HistoryRetentionPolicyTests`; what metric history keeps: the newest
    24 hours whole, then per 5 minutes the first sample and its peak, for
    7 days. `StoreFailureSurfacingTests` and `StoreIsolationTests` in
    QA/LogicChecks check the same rule in memory and on disk.
  - `SSHConnectTimingLogicTests`; connect-phase timing aggregator
    (used in a debug build with `NODEX_SSH_CONNECT_TIMING=1`).
- QA/LogicChecks suites:
  - `SSHRuntimePolicyLogicTests`; shell-runner reset, and the sudo
    wrapper through a real shell; auth/parse failures must never trip a
    reset. `NodexCorePolicyTests` pins the wrapper to `sudo -n`.
  - `RedactionPropertyTests`; covered secret-shape redaction, including
    quoted values, URL user-info credentials, HTTP cookie headers, and AWS
    access-key IDs; each case remains idempotent and leak-free.
  - `KeychainAccessibilityChecksTests`; single-surface Keychain
    access in Models.swift, strict accessibility tier, iCloud-sync
    disabled, no weaker tier anywhere.
  - `NIOSSHAlgorithmAllowlistTests`; app code leaves the algorithm lists
    of NIOSSH alone.
  - `SSHStatusMarkerCheckTests`; producer (`SSHDirectCommandRunner`)
    and consumer (`CommandStatusParser`) marker shape stay in sync.
- QA/SSHRuntimeChecks suites:
  - `HostKeyExchangeTests` and `HybridNegotiationTests`; the client offers
    exactly the listed ciphers, MACs, key exchanges and host key
    algorithms. Tripwire on a bump of the vendored NIOSSH that adds a weak
    one.
- Code-shape invariants:
  - `MetricRecordData` retains
    `#Index<MetricRecordData>([\.serverId, \.timestamp], [\.timestamp])`
    so chart and eviction queries remain index-driven.
  - Enforced by `CodeShapeTests`: the `#Index` above is present, and
    `Nodex/` has no `try!`, `as!` or `!!` outside comments and strings.
  - Manual review, not enforced: `MetricsStore` bulk deletes use
    `context.delete(model:)` (whole table, allowed in a reset path such as
    `resetAll`) or `delete(model:where:)` for partial eviction, not
    fetch + loop-delete (O(1) Swift-side memory on long histories). They run
    as `bulkDelete` of `StorePersistence`, after the save (D152). The one
    exception is `thinPersistedRows`, whose choice depends on the values: it
    reads the rows of one server between 24 hours and 7 days old, at most
    once per 5 minutes.

## Legal texts

- With the network off, open Settings > Third-Party Notices. The summary, the list of components and the Apache License are all there, without a warning at the top.

## Background alerts

- Check notification permission denial and per-server opt-in.
- Confirm phone-side probes and unavailable on-host facts produce the expected findings without weakening Keychain access.
- Check new findings, severity escalation, snooze, acknowledgement, recovery, and the per-server last-check display.
- Record real-device scheduling observations separately from policy tests. Background refresh has no guaranteed interval.

## Widgets

- Check that the signed app and the signed widget extension both have the App Group `group.com.magrathean.nodexApp.health` (`codesign -d --entitlements - <path>` on the `.app` and on the `.appex` in its `PlugIns` folder).
- Add each size: small, medium, inline, circular, and rectangular.
- On a clean install the widget says "No health data". Turn background alerts on for one server and it says "Not checked yet"; turn them off again and it says "No servers checked".
- After a background check, the result and the check time match what the app shows for that server.
- When every check is more than an hour old, the widget says "Out of date", never "All clear".
- When some servers are unchecked, out of date, or only partly checked, a clear result says "Clear, incomplete".
- Turn alerts off for a server, and the widget no longer counts it. Delete another that has alerts on: its result goes at once, and the widget does not count it as unchecked.

## Telemetry

- Confirm that the symbols of the release archive are listed on the crash server ([release workflow](../docs/development/release.md#archive-and-upload)).
- Install a build of the release commit on a simulator and crash it without a debugger attached: `SIMCTL_CHILD_MAGRATHEAN_TELEMETRY_TEST=crash xcrun simctl launch booted <bundle ID>`. Launch it again without the variable and confirm that the crash report arrives with the right version and build.
- Open some tabs, then open the app again the next day and confirm that the usage events arrive. They become due at a random time one to seven hours after midnight UTC and go out when the app next comes to the foreground.
- Read both on the server: they hold no server name, address, user name, service name, or command output, and match the list in [SECURITY.md](../.github/SECURITY.md#telemetry).
- With the owner's approval, close the remote switch for Nodex, bring the app to the foreground, and confirm that no new event or crash report arrives. Open the switch again and record both times.
