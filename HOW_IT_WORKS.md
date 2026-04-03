# How Nodex Works

## 1) App Startup

- `Nodex/App/NodexApp.swift` creates the shared `AppViewModel`, `SubscriptionManager`, and SwiftData container.
- `DataMigration` runs once to move legacy UserDefaults data into SwiftData.
- `KnownHostsStore` is configured so SSH host key checks can read/write trusted fingerprints.
- `ContentGate` decides whether to show onboarding, paywall, or the main tabs.

## 2) Onboarding And Connection Setup

- `OnboardingFlow` collects host, port, distro, username, and auth method.
- Authentication is tested with a real SSH command (`echo ok`) before completion.
- Credentials are written to Keychain and linked from `HostConfig`.
- **Encrypted SSH keys** — if the imported key is encrypted, the user is prompted for its passphrase. The passphrase is stored as a separate Keychain companion entry via `KeychainID.passphraseCompanion(for:)`, never alongside the key data.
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

### SSH Authentication Flow

Authentication methods are dispatched via `AuthMethod`:
- **Password** — read from Keychain by secret ID.
- **SSH key data** — key bytes read from Keychain; passphrase (if any) read from a companion Keychain entry (`KeychainID.passphraseCompanion(for: secretID)`). Decryption handled by `OpenSSHPrivateKeyParser`.
- **Key file** — loaded from disk, no passphrase support (local files assumed unencrypted).

`AuthMethod.diagnosticDescription` provides safe logging without exposing secrets or keychain IDs.

### Key Validation

`SSHKeyStore.importKey(name:data:passphrase:)` validates keys on import:
- Attempts to parse without passphrase first.
- If parsing detects encryption, prompts the user for a passphrase.
- On success, stores both key data and passphrase as separate Keychain entries.
- Computes and stores the key fingerprint.

## 4) Host Key Trust And Verification

- During handshake, the server key is fingerprinted (SHA256 format).
- **Fingerprint normalization** — `normalizeSSHFingerprint()` strips `SHA256:` prefix and trailing `=` padding to ensure consistent comparison across all code paths (trust store, executor, onboarding).
- If known and matching, connection proceeds.
- If unknown, the app prompts the user to trust or reject the key.
- If changed, connection is rejected and mismatch details are shown.
- Accepted keys are persisted in SwiftData via `KnownHostKeyRecord`.
- On read, stored fingerprints are re-normalized and updated if the format differs (migration safety).

## 5) Metrics Collection Pipeline

- `AppViewModel` runs a poll loop when connected.
- **Config capture** — poll functions capture `hostConfig` at the start and pass it to detached tasks. Guards (`guard selectedServerID == config.id`) prevent stale data from being applied after a server switch.
- Fast poll executes every configured interval (minimum 2 seconds) for CPU/memory/net/diskstats core data.
- Slow poll runs about every 60 seconds for static or slow-changing data (mounts, routes, public IP, thermal extras).
- **Public IP task lifecycle** — `publicIPTask` is tracked and cancelled on disconnect or server switch, with `defer` cleanup.
- Raw command output is sectioned (`[CPU_STAT]`, `[MEMINFO]`, etc.) and parsed by `Parsers`.
- Parsed snapshots are transformed into UI-ready models (`OverviewMetrics`, `NetworkInterfaceSample`, and others).
- Recent samples are appended to in-memory history arrays for charts and sparklines.

## 6) Network Streaming

- When the Network tab is active and the user starts it, `NetworkMonitorService` begins a continuous remote stream of `/proc/net/dev`.
- Streaming no longer auto-starts; it respects the manual Start/Stop UI control.
- Rates are computed from counter deltas over time and emitted on an async stream.
- When leaving the tab or disconnecting, streaming is stopped to reduce load.

## 7) Services, Alerts, And Journals

- Services are fetched from `systemctl` output and mapped to normalized states.
- **Services seed task** — `servicesSeedTask` is tracked for cancellation when switching servers.
- Alert polling reads recent journal JSON output and aggregates repeated events.
- Alerts are prioritized by severity and tied to service state when possible.
- Service journal screens fetch scoped journal lines per selected unit.
- If elevated journal access is needed, sudo is primed and then reused.

## 8) Actions And Sudo

- Service and power actions are executed as shell commands through SSH.
- For non-root users, privileged commands use sudo wrappers.
- Sudo tickets are validated (`sudo -n true`) and refreshed (`sudo -S -v`) as needed.
- Failures return user-visible command output or normalized error messages.

### Connection Lifecycle

- `connect()` captures `hostConfig` as `target` at the start. All seed functions accept the config explicitly: `seedInitialSnapshotIfNeeded(for:)`, `seedServicesIfNeeded(for:)`, `seedPublicIPIfNeeded(for:)`.
- `disconnect(markManual:preservePrefetch:)` supports graceful reconnection (background expiry no longer marks as manual disconnect, preserving reconnect eligibility).
- `reconnectWithBackoff()` uses exponential backoff with jitter, also capturing the target config at start.

## 9) Persistence Model

- Server configs, known hosts, and metric history are persisted with SwiftData.
- Metrics are retained in rolling windows and trimmed to avoid unbounded growth.
- **Metrics deletion** — `MetricsStore.clearRecords(for:)` and `clearAllRecords()` delete rows from the SwiftData context directly and rewrite the UserDefaults fallback store. Save tasks are cancelled before clearing.
- **Host deletion cleanup** — removing a server also deletes its metrics history, keychain entries (including passphrase companions), and known host records.
- Key secrets are not persisted in SwiftData; only Keychain references are stored.
- On simulator, Keychain operations have a controlled fallback path for local testing.

## 10) Subscription And Access Gating

- `SubscriptionManager` loads the product (`01`) via StoreKit.
- Entitlement refresh checks verified transactions and maps to `active`, `trial`, or `inactive`.
- `ContentGate` and onboarding use this status to permit or block access.
- Build flags can bypass gating for dev/internal builds.

