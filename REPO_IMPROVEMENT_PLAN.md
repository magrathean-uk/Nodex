# Repository Improvement Plan

## 1) Snapshot

- **Purpose:** Mobile app for monitoring remote servers over SSH, providing live metrics, service controls, alerts, and history — all without installing agents on the target hosts.
- **Key user journeys:**
  - Onboard a new server (enter host details, authenticate, verify connection, trust host key)
  - Monitor live CPU/memory/disk/network metrics on a connected server
  - View and control systemd services (start/stop/restart/enable/disable)
  - Review alerts from journal events and failed service state
  - Switch between multiple servers with favorites
  - View historical metrics and export CSV
  - Subscribe via in-app purchase to unlock full access
- **Build/run/test entry points:**
  - Open `Nodex.xcodeproj` in the IDE, select `Nodex` or `Nodex Dev` scheme, build and run on device or simulator.
  - CLI: `xcodebuild -project Nodex.xcodeproj -scheme Nodex -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 16'`
  - No automated test targets exist. No CI/CD pipeline is configured.

## 2) Top Risks (P0 Only)

- **No automated tests exist.** The project has zero test targets (`project.pbxproj` contains only `com.apple.product-type.application`). Every core flow — SSH connection, metric parsing, subscription gating, data migration, host key verification — can regress silently.
  - Evidence: `grep -c "Test\|test" project.pbxproj` returns 0; no `*Tests.swift` files exist anywhere.
  - Failure mode: Any change to parsers, SSH logic, or data models can ship broken to users with no safety net.
  - Fix: Add a test target; start with unit tests for `Parsers.swift`, `AlertEngine`, `DataMigration`, `KeychainHelper`, and `OpenSSHKeyParser`.

- ✅ **`HostConfig` is not `Sendable` but is passed across actor boundaries.** — FIXED. Added `Sendable` conformance to `HostConfig`, `ServerCapabilities`, `AuthMethod`, `DistroFamily`, and all model structs/enums (35+ types total in `Models.swift`, plus `SectionedSSHOutput`, `AlertEngine`, `AlertsAggregationResult`).

- ✅ **`ServerCapabilities.hasDocker` exists in the domain model but is not persisted.** — FIXED. Added `hasDocker: Bool = false` to `ServerConfigRecord` and wired it in `init(from:)` and `toHostConfig()`.

- ✅ **Sudo password stored in Keychain can be persisted indefinitely.** — ALREADY HANDLED. The `ServerDetailView` already includes a "Clear saved password" button for sudo credentials (line 741-751 in `SettingsView.swift`).

## 3) Prioritised Backlog

| Priority | Area | Problem / Symptom | Status | Evidence | Proposed Change | Acceptance Criteria | Verification | Complexity |
|----------|------|--------------------|--------|----------|-----------------|---------------------|--------------|------------|
| P0 | Testing | Zero automated tests | ⬜ TODO | No test target in `project.pbxproj`; no `*Tests.swift` files | Add unit test target; write tests for `Parsers.swift` (section splitting, CPU/memory/services parsing), `AlertEngine.aggregateAlerts`, `DataMigration`, `OpenSSHKeyParser`, `KeychainHelper` | ≥30 unit tests covering all parser functions and alert aggregation; all pass on CI | `xcodebuild test` passes | L |
| P0 | Correctness | `HostConfig` not `Sendable` — passed across actor boundaries | ✅ DONE | `Models.swift:286`; SSHClient actor methods accept `HostConfig` | Add `: Sendable` to `HostConfig`, `ServerCapabilities`, `AuthMethod`, `DistroFamily`, all value-type models | Builds clean with `SWIFT_STRICT_CONCURRENCY = complete` | Build succeeds with no concurrency warnings | M |
| P0 | Data | `hasDocker` capability not persisted in data layer | ✅ DONE | `Models.swift:311` vs `PersistentModels.swift` (missing field) | Add `hasDocker: Bool = false` to `ServerConfigRecord`; update `init(from:)` and `toHostConfig()` | Docker capability survives app restart | Manual: enable Docker on remote host, reconnect after app restart, verify `capabilities.hasDocker == true` | S |
| P0 | Security | Sudo password persists indefinitely in Keychain | ✅ DONE | Already in `SettingsView.swift` line 741-751 | "Clear Sudo Password" button exists in ServerDetailView | User can clear sudo credential | Manual: verify Keychain entry is removed | S |
| P1 | Build | `SWIFT_STRICT_CONCURRENCY` is not set in build settings | ⬜ TODO | `project.pbxproj` — no `SWIFT_STRICT_CONCURRENCY` entry | Set `SWIFT_STRICT_CONCURRENCY = complete` in project build settings | All existing code compiles without concurrency warnings or errors | Clean build with setting enabled | M |
| P1 | Correctness | `@unchecked Sendable` on 6 types bypasses compiler checks | ⬜ TODO (NIO-specific, acceptable for now) | `PTYShellSession.swift:5,17,53`, `SSHShellSession.swift:5`, `RealSSHExecutor.swift:823,1063` | Audit each `@unchecked Sendable` type; replace with `actor`, `nonisolated(unsafe)`, or correct synchronization; document remaining exceptions | Each `@unchecked Sendable` usage has a documented rationale or is eliminated | Code review + concurrency sanitizer run | M |
| P1 | Correctness | `DispatchQueue.global().async` in `AppViewModel` (line ~1160) bypasses structured concurrency | ✅ DONE | `AppViewModel.swift:1160` | Replaced with `Task.detached(priority: .userInitiated)` | No GCD calls remain in `AppViewModel` | Grep for `DispatchQueue` returns 0 results | S |
| P1 | Correctness | `DispatchQueue.main.asyncAfter` in design system bypasses actor isolation | ✅ DONE | `DesignSystem.swift:206,428` | Replaced with `Task { try await Task.sleep(…) }` in `BounceOnTapModifier` and `StaggeredRevealModifier` | No `DispatchQueue.main.asyncAfter` calls remain | Grep verification: 0 results | S |
| P1 | Maintainability | `AppViewModel.swift` is 2016 lines — monolithic state holder | ⬜ TODO | `AppViewModel.swift` | Extract discrete concerns: connection management, polling loop, service actions, server CRUD into focused types or extensions | `AppViewModel.swift` ≤800 lines; each extracted module has clear public API | Build + manual smoke test | L |
| P1 | Maintainability | `Models.swift` is 762 lines with all domain types in one file | ⬜ TODO | `Models.swift` | Split into logical files: `AuthModels.swift`, `MetricModels.swift`, `ServiceModels.swift`, `NetworkModels.swift` | Each file ≤200 lines; no circular dependencies | Build succeeds | S |
| P1 | UI/UX | Minimal accessibility support — only 4 `.accessibilityLabel` uses across entire UI | ⬜ TODO | `grep -c accessib` across all `.swift` files | Add `accessibilityLabel` to all interactive elements, metric displays, and status indicators; ensure all charts have `accessibilityRepresentation` | VoiceOver can navigate all tabs and read all metric values | VoiceOver manual testing on each screen | M |
| P1 | UI/UX | No Dynamic Type support — all typography uses fixed `Font.system(size:)` in `DesignTokens.swift` | ✅ DONE | `DesignTokens.swift:3-13` — all `Font.system(size:…)` | Replaced with `Font.TextStyle`-based definitions (`Font.title2`, `.body`, `.footnote`, `.caption`, etc.) | Text scales correctly at all accessibility text sizes | Test with largest and smallest Dynamic Type settings | M |
| P1 | Observability | Mixed logging: `print()`, `debugPrint()`, no structured logging | ✅ DONE | `DataContainer.swift:31`, `DataMigration.swift:41-84`, `Stores.swift:405`, `Parsers.swift:611` | Adopted `os.Logger` with subsystem + category (`Logging.swift`); replaced all `print`/`debugPrint` with category-specific loggers (`Logger.data`, `Logger.ssh`, `Logger.network`, `Logger.ui`) | All log output uses `Logger`; `#if DEBUG` guards remain only for verbose diagnostics | Grep for bare `print(` returns 0 results outside `#if DEBUG` | M |
| P1 | Build | No CI/CD pipeline exists | ⬜ TODO | No `.github/workflows` directory | Add GitHub Actions workflow for build + test on push/PR | PRs are validated with build + test before merge | Workflow runs green on `main` | M |
| P1 | Performance | `MetricsStore.loadRecords()` fetches up to `maxRecordsPerServer * 4` (11,520 records) on every launch | ⬜ TODO | `MetricsStore.swift:244-246` | Lazy-load only recent window; load older data on demand when user opens History | App launch with large metric history is ≤1s slower than empty state | Instruments: measure launch time with 10k+ records | M |
| P2 | Maintainability | Dual design system: both `DS` (DesignTokens) and `SurfaceColor`/`AppTypography`/`Spacing`/`Radii` (DesignSystem) coexist | ✅ DONE | `DesignTokens.swift` vs `DesignSystem.swift` | Deprecated `SurfaceColor`, `AppTypography`, `Spacing`, `Radii` with `@available(*, deprecated)` markers; migrated remaining usages in `ChartsView.swift` to `DS` namespace | Only one design system entry point; legacy aliases emit deprecation warnings | Build + visual diff of all screens | M |
| P2 | Maintainability | `HistoryView` is embedded inside `MetricsStore.swift` (a data store file) | ✅ DONE | `MetricsStore.swift:284-530` | Moved `HistoryView` and `HistoryChart` to `UI/Screens/History/HistoryView.swift`; replaced Canvas-based chart with Swift Charts framework; updated Xcode project file | View code and store code are in separate files | Build succeeds | S |
| P2 | Security | Simulator Keychain fallback stores secrets in `UserDefaults` | ⬜ TODO | `Models.swift:108-118` (simulator fallback writes to `UserDefaults`) | Add prominent `#warning` or `assert` to prevent accidental release with simulator-only code; ensure `#if targetEnvironment(simulator)` guards are watertight | No Keychain fallback code is reachable in release builds | Grep for `simulatorFallbackPrefix` in release build output | S |
| P2 | Data | No data model versioning — schema changes will crash on migration | ⬜ TODO | `DataContainer.swift` uses `ModelConfiguration` without `VersionedSchema` | Implement `VersionedSchema` and `SchemaMigrationPlan` for future-proof schema evolution | Schema changes include a migration step; existing data survives upgrade | Add/remove a field and verify migration | M |
| P2 | Performance | `BigUInt` in `RSAKeySupport.swift` is a custom arbitrary-precision integer implementation (300+ lines) | ⬜ TODO | `RSAKeySupport.swift:264-520` | Evaluate replacing with platform-native `SecKey` operations or a maintained library; if custom impl is kept, add unit tests | RSA operations covered by tests; performance is acceptable for 4096-bit keys | Benchmark test for key parsing + signing | M |
| P2 | Security | SSH commands use string interpolation for service names — potential command injection | ✅ DONE | `Models.swift:659` (`ServiceAction.command`), `SSHCommands.swift:75` (`serviceJournal`), `Stores.swift:300,320` | Added character-allowlist sanitizer (`[a-zA-Z0-9\-_.@:]`) in `ServiceAction`, `SSHCommand`, and `MonitoringService` | Service name with special characters (e.g., `; rm -rf /`) does not execute arbitrary commands | Unit test with adversarial input | S |
| P2 | Correctness | `OverviewMetrics` created with `makeEmptyOverview()` has stale `timestamp: Date()` | ✅ DONE | `AppViewModel.swift` | Changed to `Date.distantPast` so UI can distinguish "no data" from "recent data" | Empty overview is visually distinct from stale data | UI shows placeholder when overview timestamp is `.distantPast` | S |
| P1 | UI/UX | Animations don't respect `accessibilityReduceMotion` | ✅ DONE | `DesignSystem.swift:200-210` (BounceOnTapModifier, PulseModifier, StaggeredRevealModifier) | Added `@Environment(\.accessibilityReduceMotion)` checks to PulseModifier, BounceOnTapModifier, and StaggeredRevealModifier | All animations disabled when reduceMotion is enabled | Manual verification | S |

## 4) Quality Gates (Definition of "Done")

- **Build hygiene:** Clean build with zero warnings under the `Debug` and `Release` configurations. `SWIFT_STRICT_CONCURRENCY = complete` passes. No `@preconcurrency` imports without documented justification.
- **Tests:** All parser functions, alert aggregation, data migration, subscription state, and SSH key parsing have unit tests. Test target runs in ≤30 seconds on CI.
- **Lint/static analysis:** Enable the `-warnings-as-errors` flag for release builds. Introduce `swift-format` or equivalent and run on pre-commit.
- **Runtime health:** No force-unwraps in production code. No crashes in a full onboarding → connect → monitor → disconnect cycle. `os.Logger` emits no `.error` level messages during normal operation. Memory graph shows no strong reference cycles in `AppViewModel` task hierarchy.
- **UX baseline:** All screens render correctly in light and dark mode. All interactive elements have accessibility labels. Dynamic Type renders correctly at accessibility sizes. Staggered animations respect `accessibilityReduceMotion`.
- **Security baseline:** No secrets in source code or `UserDefaults` (outside simulator guard). Keychain items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. SSH host key verification cannot be bypassed programmatically. Service action commands are sanitized against injection.

## 5) Design/UX Alignment Notes

- **Current UI patterns:** Tab-based navigation (Overview, Network, Services, Alerts, Settings). Glass-card design system with gradient backgrounds and rounded corners. Metric tiles with numeric transition animations. Segmented controls for filter/period selection.
- **Inconsistencies / UX debt:**
  - Two competing design systems coexist: `DS` namespace (`DesignTokens.swift`) and `SurfaceColor`/`AppTypography`/`Spacing`/`Radii` (`DesignSystem.swift`). Some views use `DS.textPrimary`, others use `SurfaceColor.textPrimary`. Evidence: `DesignTokens.swift:1-50` vs `DesignSystem.swift:212-260`.
  - ✅ Font sizing in `DesignTokens.swift` now uses semantic `Font.TextStyle`-based definitions (`.title2`, `.body`, `.footnote`, `.caption`, etc.) for Dynamic Type support.
  - ✅ `HistoryChart` moved out of `MetricsStore.swift` to `UI/Screens/History/HistoryView.swift` and replaced with Swift Charts framework.
  - Connection error states show raw error messages from `SSHError.errorDescription` — these can be technical and confusing to non-technical users.
- **Proposed design corrections:**
  - ✅ Unified design tokens under `DS` namespace. Deprecated `SurfaceColor`, `AppTypography`, `Spacing`, `Radii` with `@available(*, deprecated)` markers.
  - ✅ Replaced `Canvas`-based `HistoryChart` with platform Charts framework for built-in accessibility, hover labels, and consistent appearance.
  - Add user-friendly error messages with suggested actions (e.g., "Connection timed out. Check that your server is reachable and the SSH port is open.").
- **Accessibility checklist:**
  - All metric tiles need `accessibilityLabel` and `accessibilityValue` (currently missing on `MetricTile`).
  - Tab bar items need `accessibilityHint` for context.
  - Service action buttons need `accessibilityLabel` (currently use only SF Symbol icons).
  - Chart views need `accessibilityRepresentation` or `accessibilityChartDescriptor`.
  - Ensure all color-only status indicators (green/yellow/red) have secondary text or shape differentiation.
  - ✅ Animations now check `accessibilityReduceMotion` in `BounceOnTapModifier`, `PulseModifier`, and `StaggeredRevealModifier`.

## 6) Performance and Resource Plan

- **Identified hotspots:**
  - `MetricsStore.loadRecords()` — fetches up to 11,520 records from persistent store on every launch (`MetricsStore.swift:244-246`). For multi-server users this compounds linearly.
  - `AppViewModel` polling loop — fast poll every 2 seconds creates SSH command, parses multi-section output, updates 20+ observable properties. Each cycle triggers cascading view updates. Evidence: `AppViewModel.swift` poll loop + `@Observable` on all state properties.
  - `Parsers.splitSections` — called on every poll; scans entire raw output string line-by-line. For large outputs (e.g., 500+ journal lines), this is linear. Evidence: `Parsers.swift:5-20`.
  - `BigUInt` custom arbitrary-precision arithmetic for RSA operations — not optimized for large keys. Evidence: `RSAKeySupport.swift:264-520`.
  - Network streaming loop runs at 0.5s intervals with continuous buffer parsing. Evidence: `Stores.swift:381-400`.
- **Proposed measurements:**
  - Instrument app launch time with `os_signpost` around `loadRecords()` and `migrateIfNeeded()`.
  - Profile poll loop with Instruments Time Profiler to identify per-cycle cost.
  - Memory graph snapshot after 1 hour of continuous monitoring to detect leaked tasks or unbounded history growth.
  - Energy gauge for network streaming — ensure background streaming does not drain battery when app is backgrounded.
- **Optimisation backlog:**
  - Lazy-load metric history: load only the latest 100 records on launch; fetch older data when the user opens History view.
  - Batch `@Observable` property updates in poll loop to reduce view diff cycles (wrap updates in a single `withObservationTracking` or use a snapshot struct).
  - Cache parsed `SectionedSSHOutput` keys as a set to avoid repeated string scanning.
  - Cancel network streaming immediately on app background (not just tab switch).

## 7) Security & Privacy Review

- **Secrets management:**
  - Credentials stored in Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — appropriate for this threat model. Evidence: `Models.swift:14`.
  - Sudo password can be persisted in Keychain indefinitely with no expiry. ✅ User can now clear it via ServerDetailView.
  - Simulator fallback stores credentials in `UserDefaults` — must never ship in release. Evidence: `Models.swift:108-118`.
  - Product ID `com.nodex.yearly` is hardcoded — acceptable; not a secret.
- **Data handling:**
  - Metric history is retained for up to 7 days in persistent store (`MetricsStore.swift:225`). Trim cutoff is calendar-based.
  - SSH command logs (`sshLogs`) are kept in memory, capped at 500 entries (`AppViewModel.swift`, `maxSSHLogEntries`). These may contain sensitive server output. Ensure they are not included in crash reports or user-facing exports.
  - CSV export writes to `FileManager.temporaryDirectory` — appropriate; no iCloud/backup leakage.
  - `PrivacyInfo.xcprivacy` exists (`App/Resources/PrivacyInfo.xcprivacy`) — verify it declares network access and Keychain usage.
- **Network hardening:**
  - All communication is over SSH (encrypted by default). No unencrypted HTTP calls for monitoring.
  - Public IP lookup uses HTTPS (`https://ifconfig.me/ip`, `https://api.ipify.org`). However, the fallback `dig` command to `resolver1.opendns.com` is unencrypted DNS. Evidence: `SSHCommands.swift:75-100`.
  - Host key verification is enforced; mismatch rejects connection. Evidence: `HostKeyTrustStore.swift`.
  - No certificate pinning — not applicable for SSH.
  - ✅ SSH command interpolation now sanitized with character-allowlist validation in `ServiceAction`, `SSHCommand`, and `MonitoringService`.
- **Supply-chain hygiene:**
  - The vendored dependency (`Packages/swift-nio-ssh`) is a local copy, not a versioned package reference. This is good for stability but means upstream security patches must be manually applied.
  - C code in `Services/SSH/Encryption/CBcrypt/` is vendored OpenBSD bcrypt. Verify it is up to date with upstream patches.
  - No dependency lockfile (expected for xcodeproj-based projects with local packages).

## 8) Technical Debt Register

| Issue | Why It Hurts | Minimal Remediation | Guardrail |
|-------|-------------|---------------------|---------| 
| `AppViewModel` is 2016 lines | Hard to review changes; high merge conflict risk; difficult to test individual behaviors | Extract connection, polling, services, and server management into focused protocols/types with clear interfaces | Lint rule or review checklist: no single file >500 lines without documented exception |
| Dual design system (`DS` + `SurfaceColor`/`AppTypography`) | Contributors don't know which to use; inconsistent styling across views | Deprecate `SurfaceColor`/`AppTypography`/`Spacing`/`Radii`; alias everything through `DS` | Compile-time deprecation warnings on old aliases |
| `HistoryView` embedded in `MetricsStore.swift` | Violates separation of concerns; makes data store file ~530 lines | Move `HistoryView` + `HistoryChart` to `UI/Screens/History/` | File naming convention: store files must not contain `View` types |
| `@preconcurrency import NIOSSH` on 7 files | Suppresses concurrency checking for the entire NIOSSH API surface; may hide real issues | Audit each usage; where possible, use `nonisolated` or explicit `Sendable` wrappers instead of blanket suppression | Track as known debt; re-evaluate when NIOSSH ships Sendable conformances |
| Custom `BigUInt` (300+ lines) for RSA | Untested, performance-sensitive math code; maintenance burden | Add comprehensive unit tests for edge cases (zero, very large keys, overflow); evaluate `Security` framework alternatives | Unit test coverage requirement for all crypto-adjacent code |
| No schema versioning for persistent models | Any model change will crash existing users on upgrade | Implement `VersionedSchema` + `SchemaMigrationPlan` before the next model change | Pre-merge check: any `PersistentModels.swift` change requires migration step |
