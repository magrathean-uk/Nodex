# Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH. It stays agentless: metrics, services, alerts, history, and container status all come from the target host over SSH.

Built by [Magrathean UK](https://magrathean.uk).

## Canonical docs

- [Agent guide](./AGENTS.md)
- [Architecture](./ARCHITECTURE.md)
- [SSH command pipeline](./docs/SSH_COMMAND_PIPELINE.md)
- [Release smoke checklist](./QA/ReleaseSmokeChecklist.md)

## Repo map

- `Nodex/App/` - app entry, scenes, assets, StoreKit config
- `Nodex/Core/` - shared utilities and design system
- `Nodex/Models/` - persisted models and local stores
- `Nodex/Services/SSH/` - SSH transport, PTY, parsers
- `Nodex/Services/Subscription/` - StoreKit entitlement logic
- `Nodex/UI/` - onboarding, server screens, settings, navigation
- `NodexUITests/` - UI flow coverage for the `Nodex Dev` scheme
- `QA/LogicChecks/` - SwiftPM logic checks
- `Packages/swift-nio-ssh/` - vendored SSH dependency

## Local build

The custom SSH dependency is checked in at `Packages/swift-nio-ssh/` so fresh
checkouts can build. It is restored unchanged from the vendored tree in
`magrathean-uk/Termex` commit `1ba40348a8ed6a642713c250329c2133ffab52c9`
(2026-01-05). This snapshot provides the custom RSA registration APIs used by
Nodex and supports the pinned Swift Crypto 3.x dependency. Its Apache 2.0
licence is included in that directory. Update this fork only as an explicit
dependency change.

Fast proof mirrors CI:

```bash
swift test --package-path Packages/NodexCore
swift test --package-path QA/LogicChecks
```

Focused logic test:

```bash
swift test --package-path QA/LogicChecks --filter <regex>
```

For app builds, source the shared environment from a sibling file or override it with `NODEX_BUILD_ENV`:

```bash
source "${NODEX_BUILD_ENV:-../build-env.sh}"
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
xcodebuild -project Nodex.xcodeproj -scheme Nodex -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

The external build environment must define `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`. Keep workstation-specific paths outside the repository.

CI builds `Nodex Dev` with `CODE_SIGNING_ALLOWED=NO`, `generic/platform=iOS Simulator`, and explicit temporary DerivedData and SwiftPM cache paths. See `.github/workflows/fast-checks.yml` for the exact hosted-runner command.

No standalone lint, format, or typecheck command is configured in this repo. SwiftPM tests and Xcode builds are the documented compiler/typecheck gates.

## Notes

- Shared schemes are `Nodex Dev` and `Nodex`.
- Both shared schemes point at `Nodex/App/Resources/Products.storekit`.
- `NODEX_SUBSCRIPTION_PRODUCT_IDS` overrides local StoreKit product IDs.
- Core diagnostics stay outside the paywall. Premium unlocks container controls, remote actions, and history export.
- Known host trust decisions stay visible in Settings -> Tools -> Known Hosts.
- Keep SSH transport, credential storage, host-key trust, StoreKit entitlement logic, and SwiftUI screens in their documented layers.
- Keep the tracked `Packages/swift-nio-ssh/` snapshot unchanged except for explicit dependency work. Treat `.build/`, `.swiftpm/`, DerivedData, logs, local overrides, and signing material as generated or local state.

## Legal

Copyright © 2026 Magrathean UK Ltd. All rights reserved.

Nodex is proprietary software. See [`LICENSE`](./LICENSE) for the full licence text. Third-party components and their licences are listed in [`license.md`](./license.md). Public availability of this repository does not grant any right to copy, modify, redistribute, or use the software outside the licence terms.

The published Nodex application (iOS) is governed by the user-facing terms published at:

- Privacy Policy — <https://nodexapp.eu/privacy/>
- Terms of Service — <https://nodexapp.eu/terms/>

### Authorised use only

Nodex enables connections to remote computer systems over SSH and the issuance of operational commands on those systems. **You may use Nodex only to access systems that you own, or to which you have explicit authorisation from the lawful owner.** Unauthorised access to a computer system is a criminal offence under the **Computer Misuse Act 1990** in the United Kingdom, the **Computer Fraud and Abuse Act** in the United States, and equivalent laws in other jurisdictions. You bear sole responsibility for ensuring that all use of Nodex complies with applicable law and with any contractual or organisational obligations to system owners.

Nodex enables operational commands (start, stop, restart, container control). You bear sole responsibility for the consequences of any command issued through Nodex, including downtime, data loss, service disruption, or breach of any service-level agreement.

### Trademarks and disclaimers

Linux is a registered trademark of Linus Torvalds. Docker is a trademark of Docker, Inc. Podman is a project of Red Hat, Inc. systemd is a project led by the systemd contributors. SSH and OpenSSH are projects of the OpenBSD project and others. tmux is a project by Nicholas Marriott and contributors. Apple, the Apple logo, iPhone, iPad, iOS, and Swift are trademarks of Apple Inc.

Nodex is **not affiliated with, endorsed by, sponsored by, or in any way officially connected to** any of these projects, companies, or rights holders. References to these names exist solely for descriptive interoperability. All trademarks remain the property of their respective owners.

### Reporting

For security issues, see [`SECURITY.md`](./SECURITY.md). For licensing or commercial enquiries, email <contact@magrathean.uk>.

---

Magrathean UK Ltd. is a company registered in England and Wales (Company No. 16955343) with registered office at 16 Caledonian Court West Street, Watford, England, WD17 1RY.
