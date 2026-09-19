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

## Working guidance — GPT-6 Astra

Based on [OpenAI's Astra prompting guidance](https://developers.openai.com/api/docs/guides/latest-model#prompting-best-practices), reviewed 2026-09-19. These are working instructions, not a change to model or API settings.

- Complete the authorized task through implementation and relevant verification. Make routine choices yourself; ask only when a missing decision materially changes the result or requires new authority. Prepare reviewable work before requesting any necessary final approval.
- Current user instructions take precedence over repository and skill guidance within system and tool constraints. Preserve explicit exclusions and owner holds. Historical plans and session notes do not grant current authorization. If a file or skill blocks progress, identify its exact path and rule.
- Keep changes small and practical. Inspect current source and Git status, preserve unrelated work, and use existing conventions. Do not add speculative abstractions, dependencies, or unrelated cleanup. Commit, push, deploy, install, and live-service changes require authorization for that action.
- Use the reasoning effort the task needs. Follow explicit project delegation rules; otherwise use subagents only when requested, with bounded independent tasks and distinct file ownership. Batch independent reads; serialize dependent operations and conflicting edits.
- Run meaningful checks for the changed behavior and required project gates. Avoid tests that merely repeat low-impact edits. Broaden or repeat verification only after changes, failures, or unresolved concerns. Distinguish local checks from device, browser, and live-service evidence.
- Write concise, plain, outcome-first updates. State what changed, why, verification, and material gaps. Avoid filler and unnecessary formatting.
- Keep durable instructions in AGENTS.md and maintained product documentation. Do not create duplicate assistant instruction files or disposable plans, transcripts, status reports, and screenshots in source directories unless requested. Preserve source, tests, fixtures, assets, licences, and operational evidence regardless of who created them.
