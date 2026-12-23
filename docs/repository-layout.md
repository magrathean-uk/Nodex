# Repository layout and local checks

## Layout

The folder map is in [AGENTS.md](../AGENTS.md#layout), and the
[architecture overview](architecture/overview.md#ownership) divides the app code further.
`Packages/magrathean-stats` and `Packages/magrathean-telemetry` are generated copies: do not
edit them here. These folders are not in the map:

- `scripts/`: upload of crash-report symbols for a release
- `marketing/app-store/`: App Store listing text and "What's New" for each version; `next` holds corrections for the coming one
- `artifacts/screenshots/`: the images that the main README shows

## Fast checks

Run from the repository root. `QA/fast-checks.sh` runs the repository guards and all three
suites; each suite also runs on its own:

```sh
swift test --package-path Packages/NodexCore      # policies and parsers
swift test --package-path QA/LogicChecks          # app logic and source invariants
swift test --package-path QA/SSHRuntimeChecks     # key parser, sign-in, host keys, SSH errors
```

For the simulator build and UI tests, see
[.github/CONTRIBUTING.md](../.github/CONTRIBUTING.md). The
[release workflow](development/release.md) covers the release build and its checks.

## Remote host requirements

The remote host needs SSH access. Optional features depend on commands available on that
host, including `systemctl`, `journalctl`, Docker or Podman, `sudo`, and common Linux
interfaces under `/proc` and `/sys`.

## Authorised use

Only connect to systems you own or are explicitly authorised to access. Operational
commands can affect services, containers, data, and availability. You are responsible for
the systems you access and the commands you issue. See the
[terms of use](https://magrathean.uk/solutions/nodex/terms/) for the full conditions.
