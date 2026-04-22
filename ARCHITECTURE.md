# Architecture

## App shell

`NodexApp` launches the app and hands off to `ContentGate`, which decides whether the user sees onboarding, the main app shell, or subscription gating. Local development usually runs through the shared `Nodex Dev` scheme with the checked-in StoreKit config.

## Data flow

1. SSH sessions collect data from Linux tools such as `/proc`, `systemctl`, `journalctl`, and container CLIs.
2. Parsers normalize that output into local models and stores under `Nodex/Models/`.
3. Polling and entitlement checks update observable state.
4. SwiftUI screens render live status, stale-data state, alerts, and history.

## Code boundaries

- `Nodex/App/` owns app entry, assets, and launch wiring.
- `Nodex/Core/` holds shared UI and utility code.
- `Nodex/Models/Data/` and `Nodex/Models/Stores/` hold persisted state, known hosts, and local security decisions.
- `Nodex/Services/SSH/` owns transport, remote command execution, and parsing helpers.
- `Nodex/Services/Subscription/` owns StoreKit product lookup and entitlement state.
- `Nodex/UI/` owns navigation, onboarding, dashboards, settings, and tool screens.

## Security

- The app stays agentless. It talks directly to the target host over SSH.
- Host-key trust is enforced before connect and can be reviewed later.
- SSH private keys are encrypted at rest.
- Do not put local credential paths, signing material, or secret-bearing setup details in docs or source.

## Test surfaces

- `QA/LogicChecks/` covers logic-level checks through SwiftPM.
- `NodexUITests/` covers app flows on the `Nodex Dev` scheme.
- Changes to SSH, trust, or subscription behavior should keep those layers isolated enough to test without rewriting the UI tree.
