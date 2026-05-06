# AGENTS.md

Read in this order:

- [Root AGENTS](/Users/bolyki/dev/source/AGENTS.md)
- [Agent index](/Users/bolyki/dev/source/AGENT_INDEX.md)
- [README](./README.md)
- [Architecture](./ARCHITECTURE.md)
- `Nodex.xcodeproj/xcshareddata/xcschemes/`

Rules:

- Source `/Users/bolyki/dev/source/build-env.sh` before Xcode or SwiftPM work.
- Keep SSH transport, credential storage, and host-key trust logic separate from UI work.
- Treat `Packages/swift-nio-ssh/` and generated Xcode or SwiftPM state as derived unless the task is about them.
- Use `QA/LogicChecks/` for logic-only regressions and `NodexUITests/` when a UI flow changes.
- Keep secrets, signing material, runtime logs, and local overrides out of the repo.
- Preserve the `Nodex Dev` StoreKit setup unless the product contract changes.

## Telemetry

- Do not add Sentry or external crash telemetry. Keep diagnostics local unless a repo runbook says otherwise.
