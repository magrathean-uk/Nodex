# Repository layout and local checks

## Layout

- `Nodex/App/`: app entry, polling, background alerts, and resources
- `Nodex/Models/`: persisted server state, credentials, known-host trust, and metric stores
- `Nodex/Services/SSH/`: SSH transport, authentication, host-key verification, PTY sessions, commands, and parsers
- `Nodex/UI/`: onboarding, navigation, dashboards, services, Docker, history, and settings
- `Packages/NodexCore/`: pure Swift policies and logic
- `QA/LogicChecks/`: SwiftPM logic checks for app behavior and source invariants
- `NodexUITests/`: UI flow and marketing screenshot tests
- `Packages/swift-nio-ssh/`: modified copy of SwiftNIO SSH (Apache-2.0; see `docs/legal/third-party-notices.md`); change it only for explicit dependency work

## Fast checks

Run from the repository root:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

For local build setup, the simulator build command, and UI tests, see
[.github/CONTRIBUTING.md](../.github/CONTRIBUTING.md). App Store listing and "What's New"
copy are under [`marketing/app-store/`](../marketing/app-store), and the
[release workflow](development/release.md) identifies the matching build and verification
evidence.

## Remote host requirements

The remote host needs SSH access. Optional features depend on commands available on that
host, including `systemctl`, `journalctl`, Docker or Podman, `sudo`, and common Linux
interfaces under `/proc` and `/sys`.

## Authorised use

Only connect to systems you own or are explicitly authorised to access. Operational
commands can affect services, containers, data, and availability. You are responsible for
the systems you access and the commands you issue. See the
[terms of use](https://magrathean.uk/solutions/nodex/terms/) for the full conditions.
