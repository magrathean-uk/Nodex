# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH. It is agentless: the app reads host metrics, services, logs, and container state through SSH commands run on the target host.

Nodex is built by [Magrathean UK](https://magrathean.uk).

## What it does

- Connects to a server with password or imported private-key authentication.
- Verifies the SSH host key before authentication. Unknown keys require an explicit trust decision and mismatches block the connection.
- Shows overview metrics, network data, services, service logs, alerts, and metric history.
- Detects Docker or Podman when available and exposes container status, images, logs, events, and guarded container actions.
- Supports sudo-backed operations through a separate PTY password step. Passwords are not included in command text.
- Provides background health checks and local notifications when enabled.
- Keeps core monitoring available while premium gates protect container actions, service actions, and history export.

The remote host needs SSH access. Optional features depend on commands available on that host, including `systemctl`, `journalctl`, Docker or Podman, `sudo`, and common Linux interfaces under `/proc` and `/sys`. Nodex does not install an agent on the host.

## Documentation

- [Architecture](./ARCHITECTURE.md)
- [SSH command pipeline](./docs/SSH_COMMAND_PIPELINE.md)
- [Background alerting](./docs/BACKGROUND_ALERTING.md)
- [Release smoke checklist](./QA/ReleaseSmokeChecklist.md)
- [Release workflow](./docs/RELEASE.md)
- [Development and live-VM verification](./CONTRIBUTING.md)
- [Security policy](./SECURITY.md)
- [Support](./SUPPORT.md)
- [Agent guide](./AGENTS.md)

## Repository layout

- `Nodex/App/`: app entry, polling, background alerts, resources, and StoreKit configuration
- `Nodex/Models/`: persisted server state, credentials, known-host trust, and metric stores
- `Nodex/Services/SSH/`: SSH transport, authentication, host-key verification, PTY sessions, commands, and parsers
- `Nodex/Services/Subscription/`: StoreKit product and entitlement handling
- `Nodex/UI/`: onboarding, navigation, dashboards, services, Docker, history, and settings
- `Packages/NodexCore/`: pure Swift policies and logic
- `QA/LogicChecks/`: SwiftPM logic checks for app behavior and source invariants
- `NodexUITests/`: UI flow and marketing screenshot tests
- `Packages/swift-nio-ssh/`: checked-in SSH dependency snapshot; change it only for explicit dependency work

## Development

The project uses Swift 6.0. The app project declares iOS 26.0 as its deployment target. `NodexCore` declares iOS 17 and macOS 13; the logic-check package declares macOS 13.

Run the fast checks from the repository root:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

Run a focused logic check with a SwiftPM test filter:

```sh
swift test --package-path QA/LogicChecks --filter 'SSHRuntimePolicyLogicTests'
```

For local build setup, the simulator build command, and UI tests, see [CONTRIBUTING.md](CONTRIBUTING.md). Source the shared environment helper when available and preserve its cache settings. Both shared schemes use `Nodex/App/Resources/Products.storekit`. Release verification uses Xcode 27, an iOS 27 simulator, and four isolated Linux VMs for real SSH and sudo checks; keep VM credentials and results outside the repository.

Complete [QA/ReleaseSmokeChecklist.md](QA/ReleaseSmokeChecklist.md) before a TestFlight or App Store submission. Background checks depend on iOS scheduling and available credentials; they do not guarantee a monitoring interval.

The current App Store release candidate is **Nodex 5.0.0 (3)**. Its listing and “What’s New” copy are in [`marketing/app-store/5.0.0/metadata`](marketing/app-store/5.0.0/metadata); the [release workflow](docs/RELEASE.md) identifies the matching build and verification evidence.

## Configuration

`NODEX_SUBSCRIPTION_PRODUCT_IDS` can override the local StoreKit product IDs. The StoreKit configuration and entitlement code are kept in the app project and `Nodex/Services/Subscription/`.

## Licensing and authorised use

Nodex is proprietary software. Read [`LICENSE`](./LICENSE) for the complete licence text and [`license.md`](./license.md) for the third-party component inventory. See [TRADEMARKS.md](TRADEMARKS.md) for the Nodex trade-mark notice. Public source availability does not grant permission to copy, modify, redistribute, or use Nodex outside the licence terms.

Only connect to systems you own or are explicitly authorised to access. Operational commands can affect services, containers, data, and availability. You are responsible for the systems you access and the commands you issue.

For security issues, follow [`SECURITY.md`](./SECURITY.md). The published app terms and privacy policy are available at [nodexapp.eu/terms](https://nodexapp.eu/terms/) and [nodexapp.eu/privacy](https://nodexapp.eu/privacy/).
