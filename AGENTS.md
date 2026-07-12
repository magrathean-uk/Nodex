# Nodex Agent Guide

Read `README.md`, `ARCHITECTURE.md`, `docs/SSH_COMMAND_PIPELINE.md`, and
`QA/ReleaseSmokeChecklist.md` before changing the relevant subsystem.

## Repo map

- `Packages/NodexCore/`: pure Swift policies and logic.
- `Nodex/App/`: app entry, resources, and StoreKit configuration.
- `Nodex/Models/`: persisted state and local security decisions.
- `Nodex/Services/SSH/`: SSH transport, commands, PTY, and parsers.
- `Nodex/Services/Subscription/`: StoreKit entitlement logic.
- `Nodex/UI/`: SwiftUI flows and navigation.
- `QA/LogicChecks/`: logic-only regression checks.
- `NodexUITests/`: app-flow tests.
- `Packages/swift-nio-ssh/`: vendored dependency; change only for an explicit
  dependency update.

## Rules

- Inspect `git status --short` first and preserve unrelated work.
- Keep SSH transport, credential storage, host-key trust, subscription logic,
  and UI concerns separated.
- Keep both shared schemes pointed at
  `Nodex/App/Resources/Products.storekit`.
- Source `/Users/bolyki/dev/source/build-env.sh` before local Xcode builds when
  it exists.
- Treat `.build/`, `.swiftpm/`, `DerivedData/`, `build/`, `xcuserdata/`, and
  generated Xcode/SwiftPM state as derived.
- Never commit keys, tokens, logs, signing material, provisioning profiles, or
  local overrides.
- Keep diagnostics local. Do not add external crash or usage telemetry.

## Verify

Fast checks mirror CI:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

App build:

```sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

Run `NodexUITests` on the `Nodex Dev` scheme when a UI flow changes. Use
`swift test --package-path QA/LogicChecks --filter <regex>` for a focused logic
test. No standalone lint, formatter, or static typecheck command is configured;
SwiftPM tests and Xcode builds are the compiler gates.

Before release, run `QA/ReleaseSmokeChecklist.md`. Report any skipped check and
its blocker.
