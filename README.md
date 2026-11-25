<p align="center">
  <img src="https://raw.githubusercontent.com/magrathean-uk/magrathean-uk/main/assets/icons/nodex.png" width="96" height="96" alt="">
</p>

<h1 align="center">Nodex</h1>

<p align="center">Agentless Linux server monitoring over direct SSH, for iPhone and iPad.</p>

<p align="center">
  <a href="https://magrathean.uk/solutions/nodex/">Website</a> ·
  <a href="docs/index.md">Documentation</a> ·
  <a href="https://magrathean.uk/solutions/nodex/privacy/">Privacy</a>
</p>

## Overview

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH. It is agentless: the app
reads host metrics, services, logs, and container state through SSH commands run on the
target host. It does not install an agent on the host.

## Features

- Connects to a server with password or imported private-key authentication.
- Verifies the SSH host key before authentication. Unknown keys require an explicit trust
  decision and mismatches block the connection.
- Shows overview metrics, network data, services, service logs, alerts, and metric history.
- Detects Docker or Podman when available and exposes container status, images, logs,
  events, and guarded container actions.
- Supports sudo-backed operations through a separate PTY password step. Passwords are not
  included in command text.
- Provides background health checks and local notifications when enabled.
- Keeps core monitoring available while premium gates protect container actions, service
  actions, and history export.

The remote host needs SSH access. Optional features depend on commands available on that
host, including `systemctl`, `journalctl`, Docker or Podman, `sudo`, and common Linux
interfaces under `/proc` and `/sys`.

## Full Access

Nodex 6 offers Full Access as a one-time purchase at US $9.99, with localized App Store
pricing. Start an optional free seven-day trial to use every app feature. The trial ends
automatically and never charges you. Core diagnostics stay free afterward; container
controls, service controls, and CSV history export require Full Access.

Restore Purchases recovers eligible existing purchases. When StoreKit returns the original
verified trial purchase for the same Apple purchase account, restore or reinstall keeps
its original seven-day end date. Existing yearly purchases retain access through their
verified expiry, and previous permanent purchases remain restorable.

## Getting started

Run the fast checks from the repository root:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

On the maintainer's machine, use the routed Clean Development paths and wrap builds and
tests with `~/.agents/skills/plan/scripts/hostload.sh run --label nodex -- <command>`.

For local build setup, the simulator build command, and UI tests, see
[.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). The current App Store release candidate
is **Nodex 6.1.0 (2)**; its listing and "What's New" copy are in
[`marketing/app-store/6.1.0/metadata`](marketing/app-store/6.1.0/metadata), and the
[release workflow](docs/development/release.md) identifies the matching build and
verification evidence. This update refreshes onboarding, Full Access, Overview and
Settings for iOS 27 and fixes the distribution picker and tmux Kill button styling.

## Repository layout

- `Nodex/App/`: app entry, polling, background alerts, resources, and StoreKit configuration
- `Nodex/Models/`: persisted server state, credentials, known-host trust, and metric stores
- `Nodex/Services/SSH/`: SSH transport, authentication, host-key verification, PTY sessions, commands, and parsers
- `Nodex/Services/Subscription/`: StoreKit product and entitlement handling
- `Nodex/UI/`: onboarding, navigation, dashboards, services, Docker, history, and settings
- `Packages/NodexCore/`: pure Swift policies and logic
- `QA/LogicChecks/`: SwiftPM logic checks for app behavior and source invariants
- `NodexUITests/`: UI flow and marketing screenshot tests
- `Packages/swift-nio-ssh/`: modified copy of SwiftNIO SSH (Apache-2.0; see `docs/legal/third-party-notices.md`); change it only for explicit dependency work

## Documentation

- [docs/index.md](docs/index.md) — documentation index.
- [AGENTS.md](./AGENTS.md) — agent guide and ownership boundaries.
- [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) — development and live-VM verification.
- [.github/SECURITY.md](.github/SECURITY.md) — security policy.
- [.github/SUPPORT.md](.github/SUPPORT.md) — support.

## Licensing and authorised use

Only connect to systems you own or are explicitly authorised to access. Operational
commands can affect services, containers, data, and availability. You are responsible for
the systems you access and the commands you issue. See the
[terms of use](https://magrathean.uk/solutions/nodex/terms/) for the full conditions.

## Licence

Nodex is proprietary; all rights reserved. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

<sub>© 2026 MAGRATHEAN UK LTD · [Legal](https://github.com/magrathean-uk/.github/blob/main/LEGAL.md)</sub>
