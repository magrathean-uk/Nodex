# Nodex architecture

## App and data flow

`NodexApp` launches the SwiftUI application. Navigation and onboarding live under `Nodex/UI/`; `AppViewModel` and its extensions coordinate connections, polling, services, containers, demo data, and background checks.

1. The SSH client verifies host identity and authenticates to a selected Linux host.
2. Remote commands collect metrics and tool output. Parsers convert output into app models.
3. Polling updates observable state and local metric history.
4. SwiftUI renders status, stale data, alerts, history, and available actions.
5. StoreKit entitlement policy determines access to premium actions and exports.

Background alerting also performs credential-free TCP and public HTTP probes from the phone. It is not an always-running server-side monitoring service.

## Full Access purchases

Nodex 6 uses two non-consumable StoreKit products: `com.magrathean.nodex.lifetime` for
the one-time Full Access purchase (US $9.99 base price, displayed with StoreKit's localized
price), and the free `com.magrathean.nodex.trial7days` for seven days of access to every
app feature. The trial never converts into a paid purchase. Core diagnostics remain free
after it ends; container controls, service controls, and history CSV export require Full
Access.

`FullAccessPurchasePolicy` in `Packages/NodexCore/` evaluates verified entitlement and
trial history. The StoreKit adapter reads `Transaction.all` and uses the earliest verified
original trial purchase date, including expired or revoked trial history. Local app
preferences do not start or reset the trial. When StoreKit restores that verified history
for the same Apple purchase account, reinstall and restore retain the original end date.
Apple sandbox/device checks remain separate evidence from local StoreKit and app-reset
tests.

Expiry comparisons use the device clock. The accepted v6 protection preserves the
original trial window for the same Apple purchase account; a client-only policy
does not guarantee enforcement after clock rollback, changing purchase accounts,
or modifying the app binary. No trusted-time service or external telemetry is used.

Legacy non-consumable `02` restores permanent access. Legacy yearly product `11` is
restore-only and grants access through its verified expiry; subscription management is
shown only for an active legacy subscription. The purchase screen follows Termex's
layout and typography with Nodex branding, plain trial details, and pinned purchase/trial
actions. Product lookup and entitlement decisions stay in the StoreKit service; the view
only presents that state and starts purchases or restore.

## Ownership

| Location | Responsibility |
|---|---|
| `Packages/NodexCore/` | Pure policies, command safety, parsers, scheduling and alert decisions |
| `Nodex/App/` | App lifecycle, polling coordination, background tasks, notifications, resources |
| `Nodex/Core/` | Shared utilities, logging and design system |
| `Nodex/Models/Data/` | SwiftData models and migration |
| `Nodex/Models/Stores/` | Credentials, keys, known hosts, settings and metric persistence |
| `Nodex/Models/Models.swift` | Shared models and the Keychain helper |
| `Nodex/Services/SSH/` | Transport, authentication, PTY sessions, remote commands and parsers |
| `Nodex/Services/Monitoring/` | Phone-side external probes |
| `Nodex/Services/Subscription/` | Product lookup, purchase and entitlement state |
| `Nodex/UI/` | Navigation, onboarding, dashboards, settings and tools |
| `Packages/swift-nio-ssh/` | Modified copy of SwiftNIO SSH (Apache-2.0); see `docs/legal/third-party-notices.md` |

Keep security decisions out of view code and pure policies independent of the iOS runtime. The vendored dependency is a separate update surface, not a place for routine app changes.

## Security and persistence

Host-key verification gates new SSH connections. Known-host decisions can be reviewed in the app. Credentials use device-only Keychain storage that requires an unlocked device; private-key storage uses encryption. Keep trust decisions, credential access, and transport responsibilities separate. Diagnostics stay local and must redact secrets.

The [SSH pipeline](ssh-command-pipeline.md) describes connection reuse, status markers and sudo. [Background alerting](background-alerting.md) describes what can run without credentials and how missing facts affect notifications. [SECURITY.md](../../.github/SECURITY.md) covers reporting and security boundaries.

## Validation surfaces

`Packages/NodexCore/Tests/` covers pure logic. `QA/LogicChecks/` adds runtime and source-contract checks. `NodexUITests/` covers app flows on the `Nodex Dev` scheme. Both shared schemes must retain the checked-in StoreKit configuration.

See [CONTRIBUTING.md](../../.github/CONTRIBUTING.md) for commands and [QA/ReleaseSmokeChecklist.md](../../QA/ReleaseSmokeChecklist.md) for release acceptance. A source-contract check cannot replace a simulator, device, StoreKit, or live SSH check.
