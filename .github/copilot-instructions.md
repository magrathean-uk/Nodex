# Copilot Instructions for Nodex

Nodex is a SwiftUI iOS app for monitoring Linux servers over SSH — live metrics, service controls, alerts, and history. No agent on the server; everything runs over SSH against `/proc`, `systemctl`, and `journalctl`.

For deeper runtime details see `HOW_IT_WORKS.md`. For the full feature inventory see `FEATURES.md`.

## Build Commands

```bash
# Development build (subscription bypass, demo mode available)
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 16' build

# Production build (subscription gating enabled)
xcodebuild -project Nodex.xcodeproj -scheme Nodex \
  -destination 'platform=iOS Simulator,name=iPhone 16' build
```

There are no app-level test targets. The vendored `Packages/swift-nio-ssh` has its own `NIOSSHTests` but no project-wide test suite exists.

No linter is configured at the project root.

## Architecture

**Tech stack:** Swift 6, SwiftUI + Observation, SwiftData, StoreKit 2, SwiftNIO + NIOSSH.

Five layers:

| Layer | Path | Role |
|-------|------|------|
| **App** | `Nodex/App/` | Entry point (`NodexApp.swift`), core state (`AppViewModel`) |
| **Models** | `Nodex/Models/` | Domain types (`Models.swift`), SwiftData entities (`Data/PersistentModels.swift`), state stores (`Stores/`) |
| **Services** | `Nodex/Services/` | SSH client/PTY runner/parsers (`SSH/`), StoreKit subscription (`Subscription/`) |
| **UI** | `Nodex/UI/` | Screens (Dashboard, Network, Services, Docker, History, Settings, Onboarding, Paywall), navigation (`RootTabView`, `ContentGate`), shared components (`Common/`) |
| **Core** | `Nodex/Core/` | Design system (`DesignSystem/`), formatters, build gates (`Utils/BuildGate.swift`), C bridging header |

**Vendored dependency:** `Packages/swift-nio-ssh/` is a local fork of SwiftNIO SSH included directly in the project.

### Data Flow

- **SSH execution:** `SSHClient` actor manages pooled connections. `PTYCommandRunner` executes commands over PTY channels separated by workload: `fast` (polling), `ops` (service commands), `logs` (journal), `actions` (privileged). Commands go through the `SSHCommand` enum; raw output is parsed by `Parsers.swift`.
- **Polling:** Fast poll (~2s) reads CPU/memory/network/disk from `/proc`. Slow poll (~60s) reads static data, routes, public IP, thermals. Both run in `AppViewModel`.
- **Network streaming:** `NetworkMonitorService` streams `/proc/net/dev` while the Network tab is active; stops when leaving the tab.
- **Services & Alerts:** `systemctl` output mapped to normalized states; alerts aggregated from `journalctl` JSON + failed services.
- **Persistence:** Server configs, known hosts, metric history → SwiftData. Credentials → Keychain via `KeychainHelper` (simulator falls back to `UserDefaults` with `nodex.keychain.simulator.` prefix). No secrets in SwiftData.

## Concurrency Model

Swift 6 strict concurrency throughout:

- **Actors** for isolated mutable state: `SSHClient`, `PTYCommandRunner`, `MonitoringService`, `NetworkMonitorService`
- **`@MainActor`** for UI-bound state: `AppViewModel`, `MetricsStore`, `SettingsState`
- All model types are `Sendable`
- Errors must conform to `LocalizedError` and `Sendable`

## Key Conventions

### SSH Commands & Parsing

- Commands dispatched via `SSHCommand` enum (`.fastPoll`, `.slowPoll`, `.services`, `.recentJournal`, `.capabilities`, etc.); `var raw: String` returns the shell command.
- Output uses section markers (`[CPU_STAT]`, `[MEMINFO]`, `[NET_DEV]`, etc.) parsed in `Parsers.swift`.
- PTY runner wraps commands with sentinels (`__NODEX_BEGIN__<id>__` / `__NODEX_END__<id>:<exitCode>__`) — never parse these manually.

### Design System

All UI uses the `DS` namespace from `Core/DesignSystem/DesignTokens.swift`. Never hardcode colors, fonts, or spacing:

```swift
DS.accent, DS.success, DS.warning, DS.destructive, DS.textPrimary, DS.cardFill
DS.titleFont, DS.sectionFont, DS.metricValueFont, DS.codeFont
DS.screenPadding, DS.cardPadding, DS.sectionSpacing, DS.cardRadius
```

Use `.glassCard()` modifier for card surfaces, `MetricTile` for stat tiles, `AppSectionHeader` for section headers.

### SwiftData Schema

Defined in `Models/Data/PersistentModels.swift`:
- `ServerConfigRecord` — connection details (credentials stored as Keychain IDs, not inline); `ServerCapabilities` stored as flat fields inline
- `KnownHostKeyRecord` — trusted SSH host keys
- `MetricRecordData` — historical metric snapshots

Domain structs (`HostConfig`, `MetricRecord`, etc.) are separate from `@Model` classes — convert with `toHostConfig()` / `convenience init(from:)`.

**Schema changes require updating `DataMigration.swift`.** Never break backward compatibility without a migration path.

### Build Flags

In `Core/Utils/BuildGate.swift`:
- `NO_PAYWALL` compile flag → `BuildGate.isDevUnlocked` returns `true`
- `DEV_UNLOCK` runtime toggle via `UserDefaults` key `com.nodex.devUnlock`
- Demo mode is a runtime toggle (`AppViewModel.isDemoMode`), not a compile flag

### Authentication & Host Keys

- Credentials stored via `KeychainHelper` in `Models/Models.swift` (not a separate `KeychainService`)
- Host keys persisted as `KnownHostKeyRecord`; mismatches trigger `HostKeyPromptCenter.shared.requestTrustDecision()`
- Sudo passwords cached per session with optional persistent save
- Local release and signing notes should point at `~/dev/creds/AuthKey_96SRQR4URV.p8` for ASC and `~/dev/creds/git.key` for GitHub auth.

### StoreKit

Product ID `"01"`, group ID `21936862`. Config at `Nodex/App/Resources/Products.storekit`. Status checked via `SubscriptionManager.entitlementStatus`.

## Guardrails

- Preserve SSH host-key verification and Keychain-backed secret storage — never weaken these.
- Keep telemetry polling and parsing off the main thread.
- Demo mode must not perform live network operations.
- Never commit secrets, signing assets, or local machine state.
- Verify commands fall back gracefully on systems missing `sysstat`, `ethtool`, `lm-sensors`, etc.
