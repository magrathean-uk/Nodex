# AGENTS.md

Read first:

- [README](./README.md)
- [Architecture](./ARCHITECTURE.md)
- [Claude guide](./CLAUDE.md)
- [SSH command pipeline](./docs/SSH_COMMAND_PIPELINE.md)
- [Release smoke checklist](./QA/ReleaseSmokeChecklist.md)
- Shared schemes in `Nodex.xcodeproj/xcshareddata/xcschemes/`
- CI in `.github/workflows/fast-checks.yml`

Optional parent docs:

- If `/Users/bolyki/dev/source/AGENTS.md` or `/Users/bolyki/dev/source/AGENT_INDEX.md` exists, read it before repo docs.
- If either parent doc is absent, do not stop. Note it as an unknown and continue from repo docs.

Rules:

- Inspect `git status --short` before editing. The tree may be dirty; keep working with user changes and do not revert them.
- Check `/Users/bolyki/dev/source/build-env.sh` before Xcode or SwiftPM work. Source it when present. If it is absent, run CI-discoverable SwiftPM checks directly when enough, and report the missing env helper if Xcode cache variables are needed.
- Keep SSH transport, credential storage, and host-key trust logic separate from UI work.
- Treat `Packages/swift-nio-ssh/` and generated Xcode or SwiftPM state as derived unless the task is about them.
- Use `QA/LogicChecks/` for logic-only regressions and `NodexUITests/` when a UI flow changes.
- Keep secrets, signing material, runtime logs, and local overrides out of the repo.
- Preserve the `Nodex Dev` StoreKit setup unless the product contract changes.

## Commands

Fast checks, from CI:

```bash
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

Focused logic check:

```bash
swift test --package-path QA/LogicChecks --filter <regex>
```

App build, when `/Users/bolyki/dev/source/build-env.sh` is available:

```bash
source /Users/bolyki/dev/source/build-env.sh
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

CI app build shape:

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'generic/platform=iOS Simulator' -derivedDataPath "$RUNNER_TEMP/NodexDerivedData" -clonedSourcePackagesDirPath "$RUNNER_TEMP/SwiftPMCache" CODE_SIGNING_ALLOWED=NO build
```

UI tests, only when a UI flow changed:

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

StoreKit scheme guard, from CI:

```bash
grep -q "../../Nodex/App/Resources/Products.storekit" "Nodex.xcodeproj/xcshareddata/xcschemes/Nodex Dev.xcscheme"
grep -q "../../Nodex/App/Resources/Products.storekit" "Nodex.xcodeproj/xcshareddata/xcschemes/Nodex.xcscheme"
```

No standalone lint, format, or typecheck command was discovered. Use SwiftPM tests and Xcode builds as the compiler/typecheck gate. Do not invent SwiftLint or swift-format steps without adding repo config first.

## Avoid editing

- `Packages/swift-nio-ssh/` unless updating the vendored SSH dependency.
- `.build/`, `.swiftpm/`, `DerivedData/`, `build/`, `xcuserdata/`, and other generated Xcode or SwiftPM state.
- Logs, local plists, `.env*`, keys, provisioning profiles, certificates, and signing material.
- `Nodex/App/Resources/Products.storekit` unless the StoreKit product contract is the task.

## Done when

- Repo docs and current git state were inspected before edits.
- Behavior is unchanged unless the user explicitly asked for app changes.
- Relevant tests or checks ran, or the blocker is named.
- StoreKit scheme references still point at `Nodex/App/Resources/Products.storekit` when schemes are touched.
- New docs name any missing command, missing local helper, or unverified assumption.

## Telemetry

- Do not add Sentry or external crash telemetry. Keep diagnostics local unless a repo runbook says otherwise.
