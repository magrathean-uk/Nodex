# Nodex architecture

## App and data flow

`NodexApp` launches the SwiftUI application. Navigation and onboarding live under `Nodex/UI/`; `AppViewModel` and its extensions coordinate connections, polling, services, containers, demo data, and background checks.

1. The SSH client verifies host identity and authenticates to a selected Linux host.
2. Remote commands collect metrics and tool output. Parsers convert output into app models.
3. Polling updates observable state and local metric history.
4. SwiftUI renders status, stale data, alerts, history, and available actions.

Only the selected server is polled. When Overview opens, Nodex also reads each of the other saved servers once, on a connection of its own (`AppViewModel+FleetCheck.swift`, D149 in [DECISIONS.md](../DECISIONS.md)).

Background alerting also probes from the phone, without credentials: a TCP connection to the SSH port, and an HTTP request to each public address that a health rule names. It is not an always-running server-side monitoring service.

## Ownership

The folder map of the whole repository, with the packages, tests and fuzz targets, is in [AGENTS.md](../../AGENTS.md#layout). This table adds detail for the app code.

| Location | Responsibility |
|---|---|
| `Nodex/App/` | App lifecycle, polling coordination, background tasks, notifications, resources |
| `Nodex/Core/` | Shared utilities, logging and design system |
| `Nodex/Models/Data/` | SwiftData models and migration |
| `Nodex/Models/Stores/` | Credentials, keys, known hosts, settings and metric persistence |
| `Nodex/Models/Models.swift` | Shared models and the Keychain helper |
| `Nodex/Services/SSH/` | Transport, authentication, PTY sessions, remote commands and parsers |
| `Nodex/Services/Monitoring/` | Phone-side external probes |
| `Nodex/Shared/` | Reader of the widget health file, compiled into the app and the widget |
| `Nodex/UI/` | Navigation, onboarding, dashboards, settings and tools |
| `NodexWidgets/` | Health widget extension; it reads the shared file and opens no connection |

Keep security decisions out of view code and pure policies independent of the iOS runtime. The vendored dependency is a separate update surface, not a place for routine app changes.

## Security and persistence

Host-key verification gates new SSH connections. Known-host decisions can be reviewed in the app. Credentials use device-only Keychain storage that requires an unlocked device; private-key storage uses encryption. Keep trust decisions, credential access, and transport responsibilities separate. SSH diagnostics stay on the device and must redact secrets.

The [SSH pipeline](ssh-command-pipeline.md) describes connection reuse, status markers and sudo. [Background alerting](background-alerting.md) describes what can run without credentials and how missing facts affect notifications. [SECURITY.md](../../.github/SECURITY.md) covers reporting and security boundaries.

## Telemetry

Nodex sends anonymous usage events to `data.magrathean.uk` and crash reports to `crash.magrathean.uk`. Usage events wait on the device until at least the next day (UTC). Both are always on: there is no setting in the app, and only a remote switch, which the app reads before it sends, can stop them. Nodex puts no server names, addresses, user names or command output in either. `Nodex/App/NodexTelemetry.swift` records the events, and [SECURITY.md](../../.github/SECURITY.md#telemetry) lists what is sent.

## Validation surfaces

`Packages/NodexCore/Tests/` covers pure logic. `QA/LogicChecks/` adds runtime and source-contract checks. `QA/SSHRuntimeChecks/` runs the real key parser, sign-in, host-key verifier and error mapper against the vendored SSH package. `NodexUITests/` covers app flows on the `Nodex Dev` scheme. The shared schemes must have no StoreKit configuration; `QA/fast-checks.sh` fails if one returns.

See [CONTRIBUTING.md](../../.github/CONTRIBUTING.md) for commands and [QA/ReleaseSmokeChecklist.md](../../QA/ReleaseSmokeChecklist.md) for release acceptance. A source-contract check cannot replace a simulator, device or live SSH check.
