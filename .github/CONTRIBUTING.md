# Working on Nodex

Nodex source is available under the [MIT License](../LICENSE). See [NOTICE](../NOTICE) for third-party licences.

## Before changing code

Check the working tree and preserve unrelated work. Follow [AGENTS.md](../AGENTS.md) and the relevant subsystem document linked from [the architecture overview](../docs/architecture/overview.md). Keep a change focused on one behavior. Discuss broad changes with the maintainer through an existing project conversation before investing in them.

Use Xcode 27 for the iOS 27 verification matrix. The app target uses Swift 6 and an iOS 26 deployment target; our own Swift packages declare Swift tools 6.4. The app's minimum deployment target differs from the packages' platform declarations.

## Fast checks

There is no hosted CI except GitHub's code scanning (`.github/workflows/codeql.yml`). Run the checks locally from the repository root with `QA/fast-checks.sh`, which runs the guards and the commands below. `Packages/NodexCore` and `Packages/SSHPlatformCrypto` also build and pass on Linux; the other suites need a Mac.

```sh
swift test --package-path Packages/NodexCore            # policies and parsers
swift test --package-path QA/LogicChecks                # app logic and source invariants
swift test --package-path QA/SSHRuntimeChecks           # key parser, sign-in, host keys, SSH errors
swift test --package-path Packages/SSHHybridKEX         # key derivation against fixed vectors
swift test --package-path Packages/SSHPlatformCrypto    # AES-CTR and RSA against CryptoExtras
swift test --package-path Packages/swift-nio-ssh        # the vendored SSH library
swift test --package-path Packages/magrathean-stats     # usage events and what they leave out
swift test --package-path Packages/magrathean-telemetry # crash reports and what they leave out
```

For example, focus the SSH runtime policy checks:

```sh
swift test --package-path QA/LogicChecks --filter 'SSHRuntimePolicyLogicTests'
```

`QA/fast-checks.sh` checks that shared schemes have no retired commerce configuration and scans for tracked generated or secret files and for private key text (`--guards-only` runs just those). There is no separate configured lint, formatting, or static typecheck command.

## Simulator build

```sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -jobs 4 \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

To keep build output elsewhere, add `-derivedDataPath`, and `-resultBundlePath` for tests. If you set `-clonedSourcePackagesDirPath`, give Nodex a folder of its own: another app can resolve different versions of the same package, and its build would replace the source files. Resolve and build with the same folder and preserve the versions in `Package.resolved`.

Use the `Nodex Dev` scheme for UI tests. Keep dependency compiler flags intact; replacing `SWIFT_ACTIVE_COMPILATION_CONDITIONS` globally also replaces Swift package defines.

## UI and release checks

Run `NodexUITests` through Xcode's Test action with the `Nodex Dev` scheme and an iOS 27 simulator. The test action includes the UI test target. Tests that need imported keys or a live SSH host use opt-in local configuration, which `NodexUITests/LiveSSHTestConfiguration.swift` reads from the environment of the test runner or from a property list with string values at `/tmp/nodex-ui-test-config.plist`. `xcodebuild` passes a variable on to the runner when its name starts with `TEST_RUNNER_`, for example `TEST_RUNNER_NODEX_UI_TEST_LIVE_HOST`. Set `NODEX_UI_TEST_LIVE_HOST`, `NODEX_UI_TEST_LIVE_USERNAME` and a key in `NODEX_UI_TEST_KEY_PATH` or `NODEX_UI_TEST_KEY_TEXT`; the password test takes `NODEX_UI_TEST_LIVE_PASSWORD` in place of a key. Without any live setting these tests are skipped. With one, a missing or unreadable host, user or key fails them. `NODEX_UI_TEST_LIVE_TOUR=1` adds a tour that only takes pictures and proves nothing by itself. A live sudo test additionally requires `NODEX_UI_TEST_LIVE_SUDO_SERVICE` and optionally `NODEX_UI_TEST_LIVE_SUDO_PASSWORD`; set `NODEX_UI_TEST_LIVE_REQUIRE_SUDO_PASSWORD=1` only for a password-protected sudo account. Use an isolated host you are authorized to test and a disposable systemd unit for restart checks. Never commit fixture credentials or test-runner configuration containing them. For the four-VM release matrix, run live tests against each guest and verify the unit's `InvocationID` changes after the UI reports success.

Complete [the release smoke checklist](../QA/ReleaseSmokeChecklist.md) and follow [the release workflow](../docs/development/release.md) before submission. Record the revision, configuration, device or simulator, checks performed, and skips in the review or release record. Passing logic checks does not establish device or live-server acceptance.

## Review material

Explain the problem, resulting behavior, and relevant checks. Include redacted screenshots when they help review a UI change. Keep credentials, server identifiers, logs, local overrides, generated build state, and signing material out of the patch. Route vulnerabilities through [SECURITY.md](SECURITY.md).
