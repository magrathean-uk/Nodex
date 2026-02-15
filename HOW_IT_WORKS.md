# How Nodex Works (v0.9)

## 1) App Startup

- `Nodex/App/NodexApp.swift` creates the shared `AppViewModel`, `SubscriptionManager`, and SwiftData container.
- `DataMigration` runs once to move legacy UserDefaults data into SwiftData.
- `KnownHostsStore` is configured so SSH host key checks can read/write trusted fingerprints.
- `ContentGate` decides whether to show onboarding, paywall, or the main tabs.

## 2) Onboarding And Connection Setup

- `OnboardingFlow` collects host, port, distro, username, and auth method.
- Authentication is tested with a real SSH command (`echo ok`) before completion.
- Credentials are written to Keychain and linked from `HostConfig`.
- Optional sudo password can be saved for privileged actions.
- For paid builds, onboarding can route through subscription before entering the app.

## 3) SSH Execution Model

- `SSHClient` is an actor that owns pooled connections keyed by host/port/user.
- Commands run through PTY-based runners (`PTYCommandRunner`) so command channels can be reused.
- Channel separation is used for different workloads:
- `fast` for frequent telemetry
- `ops` for services/processes/capability checks
- `logs` for journal reads
- `actions` for privileged operational commands
- Some one-off calls use direct execution for quick priming and onboarding tests.

## 4) Host Key Trust And Verification

- During handshake, the server key is fingerprinted (SHA256 format).
- If known and matching, connection proceeds.
- If unknown, the app prompts the user to trust or reject the key.
- If changed, connection is rejected and mismatch details are shown.
- Accepted keys are persisted in SwiftData via `KnownHostKeyRecord`.

## 5) Metrics Collection Pipeline

- `AppViewModel` runs a poll loop when connected.
- Fast poll executes every configured interval (minimum 2 seconds) for CPU/memory/net/diskstats core data.
- Slow poll runs about every 60 seconds for static or slow-changing data (mounts, routes, public IP, thermal extras).
- Raw command output is sectioned (`[CPU_STAT]`, `[MEMINFO]`, etc.) and parsed by `Parsers`.
- Parsed snapshots are transformed into UI-ready models (`OverviewMetrics`, `NetworkInterfaceSample`, and others).
- Recent samples are appended to in-memory history arrays for charts and sparklines.

## 6) Network Streaming

- When the Network tab is active, `NetworkMonitorService` starts a continuous remote stream of `/proc/net/dev`.
- Rates are computed from counter deltas over time and emitted on an async stream.
- When leaving the tab or disconnecting, streaming is stopped to reduce load.

## 7) Services, Alerts, And Journals

- Services are fetched from `systemctl` output and mapped to normalized states.
- Alert polling reads recent journal JSON output and aggregates repeated events.
- Alerts are prioritized by severity and tied to service state when possible.
- Service journal screens fetch scoped journal lines per selected unit.
- If elevated journal access is needed, sudo is primed and then reused.

## 8) Actions And Sudo

- Service and power actions are executed as shell commands through SSH.
- For non-root users, privileged commands use sudo wrappers.
- Sudo tickets are validated (`sudo -n true`) and refreshed (`sudo -S -v`) as needed.
- Failures return user-visible command output or normalized error messages.

## 9) Persistence Model

- Server configs, known hosts, and metric history are persisted with SwiftData.
- Metrics are retained in rolling windows and trimmed to avoid unbounded growth.
- Key secrets are not persisted in SwiftData; only Keychain references are stored.
- On simulator, Keychain operations have a controlled fallback path for local testing.

## 10) Subscription And Access Gating

- `SubscriptionManager` loads the product (`com.nodex.yearly`) via StoreKit.
- Entitlement refresh checks verified transactions and maps to `active`, `trial`, or `inactive`.
- `ContentGate` and onboarding use this status to permit or block access.
- Build flags can bypass gating for dev/internal builds.

