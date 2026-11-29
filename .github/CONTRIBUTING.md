# Working on Nodex

Nodex is proprietary. Read [LICENSE](../LICENSE) before using or proposing changes to the source. This guide describes the development workflow and does not grant additional rights.

## Before changing code

Check the working tree and preserve unrelated work. Follow [AGENTS.md](../AGENTS.md) and the relevant subsystem document linked from [the architecture overview](../docs/architecture/overview.md). Keep a change focused on one behavior. Discuss broad changes with the maintainer through an existing project conversation before investing in them.

Use Xcode 27 for the iOS 27 verification matrix. The app target uses Swift 6 and an iOS 26 deployment target; the pure Swift packages declare Swift tools 6.0. The app's minimum deployment target differs from the packages' platform declarations.

## Fast checks

There is no hosted CI. Run the checks locally from the repository root with `QA/fast-checks.sh`, which runs the guards below and these commands; on the maintainer's machine run it through Clean Development (`clean-development run --session session-only -- <command>`) so SwiftPM's shared cache stays on the approved development drive:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
swift test --package-path QA/SSHRuntimeChecks
```

For example, focus the SSH runtime policy checks:

```sh
swift test --package-path QA/LogicChecks --filter 'SSHRuntimePolicyLogicTests'
```

`QA/fast-checks.sh` also checks StoreKit scheme references and tracked generated or secret files (`--guards-only` runs just those). There is no separate configured lint, formatting, or static typecheck command.

## Simulator build

For the maintainer's shared environment, set `NODEX_BUILD_ENV` to a local helper or use the sibling `../build-env.sh`. Source that helper before a local Xcode build when it exists. It must supply `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` for this command:

```sh
source "${NODEX_BUILD_ENV:-../build-env.sh}"
: "${XCODE_DERIVED_DATA_PATH:?Set in the local build environment}"
: "${SWIFTPM_SHARED_CACHE:?Set in the local build environment}"
clean-development run --session session-only -- \
  xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
    -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE/Nodex" \
    CODE_SIGNING_ALLOWED=NO build
```

If the helper is missing, set `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` to explicit, writable locations on the approved development drive. Supply `-resultBundlePath` for tests and `-archivePath`/`-exportPath` for release work on that drive too.

Keep Nodex's package checkouts in the `Nodex` subdirectory of the routed
`SWIFTPM_SHARED_CACHE`; leave the environment variable intact. Different apps can
resolve different versions of the same package, so sharing the checkout directory
itself can replace source files during another app's build. Resolve and build with
the same checkout path and preserve the versions in `Package.resolved`.

Both `Nodex Dev` and `Nodex` use `Nodex/App/Resources/Products.storekit`. Use the Dev scheme for local StoreKit scenarios and UI tests.

The commerce UI tests disable the development purchase bypass with `-NODEX_UI_TEST_STOREKIT` together with the existing UI test bootstrap. Keep dependency compiler flags intact; replacing `SWIFT_ACTIVE_COMPILATION_CONDITIONS` globally also replaces Swift package defines.

For ASC pricing, use explicit price point IDs from `asc iap pricing price-points list`. The installed ASC CLI's `--price`/`--tier` resolver writes a tier cache to `~/.asc/cache` despite `ASC_CONFIG_PATH`; preserve any resulting cache under `$XDG_CACHE_HOME/asc` and remove empty home directories before the final audit.

The maintainer's local workflow uses [Clean Development](https://github.com/magrathean-uk/clean-development) with `CLEAN_DEVELOPMENT_ROOT` on the approved 4TB drive. Route child commands through it and give Xcode and SwiftPM explicit native output paths; Clean Development does not replace `-derivedDataPath`, `-clonedSourcePackagesDirPath`, or SwiftPM's `--scratch-path`.

## UI and release checks

Run `NodexUITests` through Xcode's Test action with the `Nodex Dev` scheme and an iOS 27 simulator. The test action includes the UI test target. Tests that need imported keys or a live SSH host use opt-in local configuration from `NodexUITests/LiveSSHTestConfiguration.swift`; missing fixtures may skip those tests. A live sudo test additionally requires `NODEX_UI_TEST_LIVE_SUDO_SERVICE` and optionally `NODEX_UI_TEST_LIVE_SUDO_PASSWORD`; set `NODEX_UI_TEST_LIVE_REQUIRE_SUDO_PASSWORD=1` only for a password-protected sudo account. Use an isolated host you are authorized to test and a disposable systemd unit for restart checks. Never commit fixture credentials or test-runner configuration containing them. For the four-VM release matrix, run live tests against each guest and verify the unit's `InvocationID` changes after the UI reports success.

Complete [the release smoke checklist](../QA/ReleaseSmokeChecklist.md) and follow [the release workflow](../docs/development/release.md) before submission. Record the revision, configuration, device or simulator, checks performed, and skips in the review or release record. Passing logic checks does not establish device, purchase, or live-server acceptance.

## Review material

Explain the problem, resulting behavior, and relevant checks. Include redacted screenshots when they help review a UI change. Keep credentials, server identifiers, logs, local overrides, generated build state, and signing material out of the patch. Route vulnerabilities through [SECURITY.md](SECURITY.md).
