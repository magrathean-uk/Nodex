# Working on Nodex

Nodex is proprietary. Read [LICENSE](LICENSE) before using or proposing changes to the source. This guide describes the development workflow and does not grant additional rights.

## Before changing code

Check the working tree and preserve unrelated work. Follow [AGENTS.md](AGENTS.md) and the relevant subsystem document linked from [ARCHITECTURE.md](ARCHITECTURE.md). Keep a change focused on one behavior. Discuss broad changes with the maintainer through an existing project conversation before investing in them.

Use an Xcode installation with the iOS 26 SDK. The app target uses Swift 6 and an iOS 26 deployment target; the pure Swift packages declare Swift tools 6.0. The app's minimum deployment target differs from the packages' platform declarations.

## Fast checks

Run from the repository root:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

For example, focus the SSH runtime policy checks:

```sh
swift test --package-path QA/LogicChecks --filter 'SSHRuntimePolicyLogicTests'
```

The [Fast Checks workflow](.github/workflows/fast-checks.yml) also checks StoreKit scheme references and tracked generated or secret files. There is no separate configured lint, formatting, or static typecheck command.

## Simulator build

For the maintainer's shared environment, set `NODEX_BUILD_ENV` to a local helper or use the sibling `../build-env.sh`. Source that helper before a local Xcode build when it exists. It must supply `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` for this command:

```sh
source "${NODEX_BUILD_ENV:-../build-env.sh}"
: "${XCODE_DERIVED_DATA_PATH:?Set in the local build environment}"
: "${SWIFTPM_SHARED_CACHE:?Set in the local build environment}"
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  CODE_SIGNING_ALLOWED=NO build
```

If the helper is missing, run the SwiftPM checks and report the missing helper as a blocker for local Xcode cache parity. Do not invent workstation cache paths. Hosted CI supplies its own temporary paths in the workflow.

Both `Nodex Dev` and `Nodex` use `Nodex/App/Resources/Products.storekit`. Use the Dev scheme for local StoreKit scenarios and UI tests.

For managing local development caches, consider [Clean Development](https://github.com/magrathean-uk/clean-development). It is optional; no setup or command routing is required by this guide.

## UI and release checks

Run `NodexUITests` through Xcode's Test action with the `Nodex Dev` scheme and an available iOS simulator. The test action includes the UI test target. Tests that need imported keys or a live SSH host use opt-in local configuration from `NodexUITests/LiveSSHTestConfiguration.swift`; missing fixtures may skip those tests. Use only a host you are authorized to test. Never commit the fixture or its credentials.

Complete [the release smoke checklist](QA/ReleaseSmokeChecklist.md) before submission. Record the revision, configuration, device or simulator, checks performed, and skips in the review or release record. Passing logic checks does not establish device, purchase, or live-server acceptance.

## Review material

Explain the problem, resulting behavior, and relevant checks. Include redacted screenshots when they help review a UI change. Keep credentials, server identifiers, logs, local overrides, generated build state, and signing material out of the patch. Route vulnerabilities through [SECURITY.md](SECURITY.md).
