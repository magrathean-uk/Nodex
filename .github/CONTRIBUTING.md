# Working on Nodex

Nodex source is available under the [MIT License](../LICENSE). See [NOTICE](../NOTICE) for third-party licences.

## Before changing code

Check the working tree and preserve unrelated work. Follow [AGENTS.md](../AGENTS.md) and the relevant subsystem document linked from [the architecture overview](../docs/architecture/overview.md). Keep a change focused on one behavior. Discuss broad changes with the maintainer through an existing project conversation before investing in them.

Use Xcode 27 for the iOS 27 verification matrix. The app target uses Swift 6 and an iOS 26 deployment target; the pure Swift packages declare Swift tools 6.0. The app's minimum deployment target differs from the packages' platform declarations.

## Fast checks

There is no hosted CI. Run the checks locally from the repository root with `QA/fast-checks.sh`, which runs the guards and the commands below. `Packages/NodexCore` also builds and passes on Linux; the other two suites need a Mac.

```sh
swift test --package-path Packages/NodexCore      # policies and parsers
swift test --package-path QA/LogicChecks          # app logic and source invariants
swift test --package-path QA/SSHRuntimeChecks     # key parser, sign-in, host keys, SSH errors
```

For example, focus the SSH runtime policy checks:

```sh
swift test --package-path QA/LogicChecks --filter 'SSHRuntimePolicyLogicTests'
```

`QA/fast-checks.sh` checks that shared schemes have no retired commerce configuration and scans for tracked generated or secret files (`--guards-only` runs just those). There is no separate configured lint, formatting, or static typecheck command.

## Simulator build

```sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -jobs 4 \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

To keep build output elsewhere, add `-derivedDataPath`, and `-resultBundlePath` for tests. If you set `-clonedSourcePackagesDirPath`, give Nodex a folder of its own: another app can resolve different versions of the same package, and its build would replace the source files. Resolve and build with the same folder and preserve the versions in `Package.resolved`.

Use the `Nodex Dev` scheme for UI tests. Keep dependency compiler flags intact; replacing `SWIFT_ACTIVE_COMPILATION_CONDITIONS` globally also replaces Swift package defines.

## UI and release checks

Run `NodexUITests` through Xcode's Test action with the `Nodex Dev` scheme and an iOS 27 simulator. The test action includes the UI test target. Tests that need imported keys or a live SSH host use opt-in local configuration from `NodexUITests/LiveSSHTestConfiguration.swift`; missing fixtures may skip those tests. A live sudo test additionally requires `NODEX_UI_TEST_LIVE_SUDO_SERVICE` and optionally `NODEX_UI_TEST_LIVE_SUDO_PASSWORD`; set `NODEX_UI_TEST_LIVE_REQUIRE_SUDO_PASSWORD=1` only for a password-protected sudo account. Use an isolated host you are authorized to test and a disposable systemd unit for restart checks. Never commit fixture credentials or test-runner configuration containing them. For the four-VM release matrix, run live tests against each guest and verify the unit's `InvocationID` changes after the UI reports success.

Complete [the release smoke checklist](../QA/ReleaseSmokeChecklist.md) and follow [the release workflow](../docs/development/release.md) before submission. Record the revision, configuration, device or simulator, checks performed, and skips in the review or release record. Passing logic checks does not establish device or live-server acceptance.

## Review material

Explain the problem, resulting behavior, and relevant checks. Include redacted screenshots when they help review a UI change. Keep credentials, server identifiers, logs, local overrides, generated build state, and signing material out of the patch. Route vulnerabilities through [SECURITY.md](SECURITY.md).
