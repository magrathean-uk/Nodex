# How Nodex Works

## 1) App Startup

- `Nodex/App/NodexApp.swift` creates the shared `AppViewModel`, `SubscriptionManager`, and SwiftData container.
- SwiftData container uses a three-stage fallback: in-place open → lightweight migration → fresh store. The app never crashes on schema changes.
- `DataMigration` runs once to move legacy UserDefaults data into SwiftData.
- `KnownHostsStore` is configured so SSH host key checks can read/write trusted fingerprints.
- `ContentGate` decides whether to show onboarding, paywall, or the main tabs.
- On auto-connect, an initial sync overlay with progress bar shows connection and data-loading steps.

## 2) Onboarding And Connection Setup

- `OnboardingFlow` collects host, port, distro, username, and auth method.
- Authentication is tested with a real SSH command (`echo ok`) before completion.
- Credentials are written to Keychain and linked from `HostConfig`.
- Encrypted SSH keys prompt for a passphrase, stored as a separate Keychain companion entry via `KeychainID.passphraseCompanion(for:)`.
- Optional sudo password can be saved for privileged actions.
- For paid builds, onboarding can route through subscription before entering the app.

## 3) SSH Execution Model

- `SSHClient` is an actor that owns pooled connections keyed by host/port/user.
- Commands run through PTY-based runners (`PTYCommandRunner`) so command channels can be reused.
- The PTY sentinel wrapper is shell-agnostic — uses `_ns` instead of `status` to avoid conflicts with zsh built-ins. Compatible with bash, zsh, and other POSIX shells.
- Channel separation is used for different workloads:
  - `fast` for frequent telemetry
  - `ops` for services/processes/capability checks/Docker
  - `logs` for journal reads
  - `actions` for privileged operational commands
- Some one-off calls use direct (non-PTY) execution for quick priming and onboarding tests.
- SSH output is capped at 10 MB to prevent memory exhaustion from runaway commands.

### SSH Authentication Flow

Authentication methods are dispatched via `AuthMethod`:
- **Password** — read from Keychain by secret ID.
- **SSH key data** — key bytes read from Keychain; passphrase (if any) read from a companion Keychain entry. Decryption handled by `OpenSSHPrivateKeyParser`.
- **Key file** — loaded from disk, no passphrase support (local files assumed unencrypted).

### Key Validation

`SSHKeyStore.importKey(name:data:passphrase:)` validates keys on import:
- Attempts to parse without passphrase first.
- If parsing detects encryption, prompts the user for a passphrase.
- On success, stores both key data and passphrase as separate Keychain entries.

## 4) Host Key Trust And Verification

- During handshake, the server key is fingerprinted (SHA256 format).
- `normalizeSSHFingerprint()` strips `SHA256:` prefix and trailing `=` padding for consistent comparison.
- If known and matching, connection proceeds.
- If unknown, the app prompts the user to trust or reject the key.
- If changed, connection is rejected and mismatch details are shown.
- Accepted keys are persisted in SwiftData via `KnownHostKeyRecord`.

## 5) Metrics Collection Pipeline

- `PollingService` owns polling timing, delta-state, and lifecycle. `AppViewModel` delegates poll orchestration to it.
- Fast poll executes every configured interval (minimum 2 seconds) for CPU/memory/net/diskstats.
- Slow poll runs about every 60 seconds for static or slow-changing data (mounts, routes, public IP, thermals).
- Config capture — poll functions capture `hostConfig` at start and guard against server switches mid-execution.
- Raw command output is sectioned (`[CPU_STAT]`, `[MEMINFO]`, etc.) and parsed by `Parsers`.
- Parsed snapshots are transformed into UI-ready models and appended to in-memory history.

## 6) Network Streaming

- When the Network tab is active and the user starts it, `NetworkMonitorService` begins a continuous remote stream of `/proc/net/dev`.
- Streaming respects the manual Start/Stop UI control.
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
- For non-root users, privileged commands use sudo wrappers (`sudo -n sh -c '...'`).
- Sudo tickets are validated (`sudo -n true`) and refreshed (`sudo -S -v`) as needed.
- Failures return user-visible command output or normalized error messages.

### Connection Lifecycle

- `connect()` captures `hostConfig` as `target` at start. All seed functions accept the config explicitly.
- `disconnect(markManual:preservePrefetch:)` supports graceful reconnection (background expiry preserves reconnect eligibility).
- `reconnectWithBackoff()` uses exponential backoff with jitter, capturing the target config at start.

## 9) Persistence Model

- `ServerPersistenceStore` owns server CRUD operations, SwiftData reads/writes, and UserDefaults fallback persistence.
- Server configs, known hosts, and metric history are persisted with SwiftData.
- Metrics are retained in rolling windows and trimmed to avoid unbounded growth.
- Host deletion cleans up metrics history, keychain entries (including passphrase companions), and known host records.
- Key secrets are not persisted in SwiftData; only Keychain references are stored.
- CSV export uses O(1) memory with async file I/O.

## 10) Subscription And Access Gating

- `SubscriptionManager` loads the product (`01`) via StoreKit.
- Entitlement refresh checks verified transactions and maps to `active`, `trial`, or `inactive`.
- `ContentGate` and onboarding use this status to permit or block access.
- Build flags can bypass gating for dev/internal builds.

## 11) Architecture Layers

| Layer | Path | Role |
|-------|------|------|
| **App** | `Nodex/App/` | Entry point, `AppViewModel`, `PollingService` |
| **Models** | `Nodex/Models/` | Domain types, SwiftData entities, `ServerPersistenceStore`, state stores |
| **Services** | `Nodex/Services/` | SSH client/PTY runner/parsers, StoreKit subscription |
| **UI** | `Nodex/UI/` | Screens, navigation, onboarding, paywall, shared components |
| **Core** | `Nodex/Core/` | Design system (`DS` namespace), formatters, build gates |

