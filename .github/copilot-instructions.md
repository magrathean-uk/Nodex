# Copilot Instructions for Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH with live metrics, service controls, and alert visibility. This document covers the essential context for working effectively in this repository.

## Quick Start

**Build and Run:**
```bash
# Open Xcode
open Nodex.xcodeproj

# Build and run on simulator
xcodebuild -project Nodex.xcodeproj -scheme Nodex -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

The project uses two schemes:
- `Nodex` – production build with subscription gating
- `Nodex Dev` – development build with demo/bypass modes enabled

## Architecture

### High-Level Structure

The app is organized into five logical layers:

1. **App** (`Nodex/App/`)
   - Entry point and app-level state orchestration
   - `NodexApp.swift` initializes SwiftData, Keychain integration, and environment
   - `AppViewModel` is the main observable state holder

2. **Models** (`Nodex/Models/`)
   - Domain models and state stores
   - SwiftData schema in `PersistentModels.swift`
   - `MetricsStore`, `SettingsState`, `HostKeyTrustStore` for state management
   - `DataMigration` handles legacy UserDefaults → SwiftData migration

3. **Services** (`Nodex/Services/`)
   - SSH client and command execution
   - SSH Parsers for converting raw command output to typed models
   - Subscription/StoreKit integration
   - All network I/O and long-running tasks

4. **UI** (`Nodex/UI/`)
   - SwiftUI screens organized by feature (Dashboard, Network, Services, etc.)
   - `ContentGate` handles onboarding/paywall routing
   - `RootTabView` is the main navigation hub
   - Common helpers in `Common/` (charts, alerts, formatting)

5. **Core** (`Nodex/Core/`)
   - Design system components and tokens
   - Formatting utilities
   - Build-gate utilities for feature flags

### Data Flow

1. **SSH Execution Model** (SwiftNIO + NIOSSH)
   - `SSHClient` is an actor managing pooled SSH connections keyed by host/port/user
   - Connections use PTY-based channels for command reuse and multiplexing
   - Channels are separated by workload: `fast` (polling), `ops` (service commands), `logs` (journal), `actions` (privileged)
   - Raw SSH output is parsed into domain models by `Parsers.swift`

2. **Polling Loop** (in AppViewModel)
   - **Fast poll** (every ~2 seconds): CPU, memory, network, disk stats from `/proc`
   - **Slow poll** (every ~60 seconds): static data, routes, public IP, thermal data
   - Metrics are stored in rolling windows in memory; persistent history is trimmed per `MetricsStore`

3. **Network Streaming** (for live network tab)
   - `NetworkMonitorService` opens a continuous stream to `/proc/net/dev`
   - Network rates are computed from counter deltas
   - Streaming stops when leaving the tab to reduce load

4. **Services & Alerts**
   - Services fetched from `systemctl` and mapped to normalized states
   - Alerts aggregated from `journalctl` JSON output + failed services
   - Alerts prioritized by severity and linked to service state

5. **Persistence**
   - Server configs, known hosts, and metric history → SwiftData
   - Credentials → Keychain via `KeychainHelper` in `Models/Models.swift` (simulator falls back to `UserDefaults`)
   - No secrets in SwiftData

## Concurrency Model

The codebase uses Swift 6 structured concurrency:

- **Actors:** `SSHClient`, `PTYCommandRunner`, `MonitoringService`, `NetworkMonitorService` for isolated mutable state
- **Observable:** `AppViewModel`, `MetricsStore`, `SettingsState` for reactive UI binding (on `@MainActor`)
- **Isolation:** All SSH I/O is actor-isolated; UI updates marshal through `@MainActor`
- **Sendable:** All model types are `Sendable` for safe cross-actor communication

When adding async operations:
- Use `@MainActor` for state that must update UI
- Use `actor` for isolated services with mutable state
- Ensure all thrown errors conform to `LocalizedError` and `Sendable`

## Key Conventions

### Parsing & Command Output

SSH command output is structured with section markers: `[CPU_STAT]`, `[MEMINFO]`, `[NET_DEV]`, etc.
- See `Parsers.swift` for all patterns
- See `SSHCommands.swift` for all commands and expected output format
- Always test parsing with real `/proc` files from your target Linux distro

All commands are dispatched through the `SSHCommand` enum (cases: `.fastPoll`, `.fastPollCore`, `.staticPoll`, `.slowPoll`, `.services`, `.recentJournal`, `.capabilities`, etc.). The `var raw: String` property returns the actual shell string.

The PTY runner wraps every command with unique sentinels: `__NODEX_BEGIN__<id>__` and `__NODEX_END__<id>:<exitCode>__`. Never parse or strip these manually — `PTYCommandRunner` handles them internally.

### Design System

All UI uses the `DS` namespace from `Core/DesignSystem/DesignTokens.swift` — never hardcode colors, fonts, or spacing values:

```swift
// Colors: DS.accent, DS.success, DS.warning, DS.destructive, DS.textPrimary, DS.cardFill, …
// Fonts:  DS.titleFont, DS.sectionFont, DS.metricValueFont, DS.metricLabelFont, DS.codeFont, …
// Spacing: DS.screenPadding, DS.cardPadding, DS.sectionSpacing, DS.cardRadius, …
```

Use the `.glassCard()` view modifier (from `Components.swift`) for all card surfaces instead of manual backgrounds. Use `MetricTile` for stat tiles, `AppSectionHeader` for list section headers.

### Error Handling

- Use `SSHError` enum for SSH-specific failures
- Provide context-specific error messages that will be shown to users
- Never expose raw SSH/command output directly; parse and humanize it

### Host Key Management

- Host keys are persisted in SwiftData as `KnownHostKeyRecord`
- On connection, keys are fingerprinted (SHA256) and checked
- Mismatches trigger `HostKeyPromptCenter.shared.requestTrustDecision()`
- This is handled in the UI layer via `HostKeyTrustPromptView`

### Authentication

- Credentials are stored via `KeychainHelper` (in `Models/Models.swift`), not a separate `KeychainService`
- On simulator, all Keychain calls transparently fall back to `UserDefaults` (prefix `nodex.keychain.simulator.`)
- Sudo passwords are cached per session; optional persistent save in settings

### Testing Linux Connectivity

Before finalizing features:
- Test against systemd-based hosts (Debian, Ubuntu, RHEL, Fedora, etc.)
- Verify commands fall back gracefully on systems without `sysstat`, `ethtool`, etc.
- Verify sudo detection and credential refresh work correctly
- Check journal JSON parsing for different systemd versions

## Build Flags & Features

See `Core/Utils/BuildGate.swift` for feature gates:

- `NO_PAYWALL` – bypass subscription entirely (`BuildGate.isDevUnlocked` returns `true`)
- `DEV_UNLOCK` – unlock via `UserDefaults` key `com.nodex.devUnlock` at runtime

Build flags are set in the scheme's run settings or via `-DNO_PAYWALL` in Xcode build settings. Demo mode is a runtime toggle (`AppViewModel.isDemoMode`) stored in `UserDefaults`, not a compile flag.

## SwiftData Schema

Persistent models defined in `Models/Data/PersistentModels.swift`:
- `ServerConfigRecord` – server connection details (credentials stored as Keychain IDs, not inline)
- `KnownHostKeyRecord` – trusted SSH host keys
- `MetricRecordData` – historical CPU/memory/network snapshots
- `ServerCapabilities` stored **inline** in `ServerConfigRecord` (flat fields, not a separate `@Model`)

The domain-layer structs (`HostConfig`, `MetricRecord`, etc.) are separate from the `@Model` classes. Use the `toHostConfig()` / `convenience init(from:)` converters to move between layers.

**Important:** If you modify the schema, ensure `DataMigration.swift` is updated to handle old versions. Never break backward compatibility without a migration path.

## Common Tasks

### Adding a New Metric

1. Add parsing logic in `Parsers.swift` (test with real `/proc` output first)
2. Add command to `SSHCommands.swift`
3. Update `MonitoringService` or polling loop to call the new command
4. Transform parsed result into UI model in `Models.swift`
5. Bind to UI in the relevant screen (e.g., `OverviewView.swift`)

### Adding a Service Action

1. Add command wrapper in `SSHCommands.swift` (with sudo if needed)
2. Call from `AppViewModel.performServiceAction()` or add new method
3. Update service state optimistically in UI
4. Refresh services list to confirm server state

### Debugging SSH Issues

1. Enable verbose logging: `grep -r "print\|os.log" Nodex/Services/SSH`
2. Add debug output in `RealSSHExecutor` or `PTYCommandRunner`
3. Use `sshLogs` in AppViewModel to inspect command/response history
4. For key issues, check `Encryption/OpenSSHKeyParser.swift` with `-vvv` manually

## Deployment & Distribution

- App uses StoreKit 2; subscription product ID is `"01"`, group ID `21936862`
- StoreKit config: `Nodex/App/Resources/Products.storekit` (attached to both schemes' Launch and Test actions)
- Subscription status checked via `SubscriptionManager.entitlementStatus`
- Paywall flow routed through `PaywallView` on first launch if unsubscribed
- Test subscriptions can be simulated in Xcode's StoreKit configuration or via sandbox test account

## Documentation

- `README.md` – overview, tech stack, and run instructions
- `HOW_IT_WORKS.md` – detailed runtime architecture and data flow
- `FEATURES.md` – complete feature inventory grouped by category
- `CHANGELOG.md` – version history and major changes
