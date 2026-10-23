# Nodex project context

Nodex is a SwiftUI SSH client app using swift-nio-ssh for transport, `Packages/NodexCore` for reusable policy, and StoreKit for entitlements.

## Architecture and references

- [Architecture overview](docs/architecture/overview.md) describes component ownership.
- [SSH pipeline](docs/architecture/ssh-command-pipeline.md) covers transport, authentication, commands, and sudo.
- [Background alerting](docs/architecture/background-alerting.md) covers probes and notification delivery.
- SSH transport, credential storage, host-key trust, StoreKit entitlements, and SwiftUI flows are separate components. `Packages/NodexCore/` contains reusable pure policies.
- Host-key verification distinguishes trusted, unknown, and changed keys. Credential storage uses the device-only unlocked Keychain tier.
- Diagnostics are local. `Packages/swift-nio-ssh/` contains the vendored dependency, with its associated licences and notices.
- Both shared schemes reference `Nodex/App/Resources/Products.storekit`.

## Command and validation reference

The fast checks used by CI are:

```sh
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
swift test --package-path QA/LogicChecks --filter <regex>
```

There is no separate configured lint or formatter gate. Local Xcode builds use `NODEX_BUILD_ENV` or the sibling `../build-env.sh`; [CONTRIBUTING.md](.github/CONTRIBUTING.md) describes the build command and helper setup. `NodexUITests` runs on the `Nodex Dev` scheme. [QA/ReleaseSmokeChecklist.md](QA/ReleaseSmokeChecklist.md) describes release smoke coverage. Source inspection, automated checks, simulator results, and device or live SSH runs provide different kinds of evidence.

The workstation environment is loaded from `~/dev/machine/env.zsh`. Its routed locations include `$TMPDIR` for session scratch, `$CLEAN_DEV_BUILDS` for throwaway build output, and tool-specific cache variables. `.clean-development.json` describes this project's build and dependency directories.

## URL migration reference

[NEXT-RELEASE-URLS.md](NEXT-RELEASE-URLS.md) records the migration to `https://magrathean.uk/solutions/<slug>/` and `contact+<slug>@magrathean.uk`.
