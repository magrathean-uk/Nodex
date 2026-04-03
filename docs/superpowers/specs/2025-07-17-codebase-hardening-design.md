# Nodex Codebase Hardening — Design Spec

**Goal:** Eliminate all UIKit dependencies, fix crash risks, harden error handling, improve performance, add robustness safeguards, and decompose the monolithic AppViewModel into focused services.

**Scope:** 76 Swift files, ~21K lines. Two-phase delivery: Phase 1 (fixes/cleanup), Phase 2 (architecture).

**Tech Stack:** Swift 6, SwiftUI, SwiftData, SwiftNIO SSH, Foundation

---

## Audit Summary

| Category | Finding | Severity | Phase |
|----------|---------|----------|-------|
| UIKit imports | 3 files (BackgroundSessionKeeper, UIHelpers, AppViewModel+Helpers) | HIGH | 1 |
| Crash risk | `preconditionFailure` in DataContainer.swift | CRITICAL | 1 |
| Error handling | 57× `try?` silently swallowing errors (20+ critical) | HIGH | 1 |
| Performance | CSV export O(n²) string concat + main thread file I/O | MEDIUM | 1 |
| Dead code | `DesignSystem.swift.bak`, unused `formatBytesTotal()` | LOW | 1 |
| Robustness | No SSH output size limits; no ActiveConnection deinit | MEDIUM | 1 |
| Architecture | AppViewModel 2,448 lines / 7 files — monolithic | MEDIUM | 2 |

---

## Phase 1: Fixes & Cleanup

### 1.1 Dead Code Cleanup

**Files:**
- Delete: `Nodex/Core/DesignSystem/DesignSystem.swift.bak`
- Modify: `Nodex/UI/Screens/Network/NetworkView.swift` — remove `formatBytesTotal()` (~line 399)

**Notes:**
- `handleOnboardingComplete` in RootTabView.swift IS used — not dead code.
- No other unused functions, backup files, or `#if false` blocks found.

---

### 1.2 UIKit Removal

#### 1.2a BackgroundSessionKeeper.swift — Foundation Replacement

**Current:** Uses `UIApplication.shared.beginBackgroundTask` / `endBackgroundTask` (UIKit).

**Replacement:** `ProcessInfo.processInfo.performExpiringActivity(withReason:using:)` (Foundation, available iOS 8.2+).

Key differences:
- `beginBackgroundTask` is non-blocking; `performExpiringActivity` blocks its calling thread
- We wrap `performExpiringActivity` in a `Task.detached` to avoid blocking any actor
- Use `OSAllocatedUnfairLock<Bool>` (from `os` module, iOS 16+) for thread-safe stop signaling between the detached block and MainActor `end()` call
- The begin/end public API stays identical — callers don't change

**New implementation pattern:**
```swift
import Foundation
import os

@MainActor
final class BackgroundSessionKeeper {
    static let shared = BackgroundSessionKeeper()

    private nonisolated let shouldStop = OSAllocatedUnfairLock(initialState: false)
    private var activityTask: Task<Void, Never>?

    func begin(named name: String = "Nodex SSH Grace",
               onExpiration: @escaping @MainActor @Sendable () -> Void) {
        end()
        shouldStop.withLock { $0 = false }
        let stopLock = shouldStop
        activityTask = Task.detached {
            ProcessInfo.processInfo.performExpiringActivity(withReason: name) { expiring in
                if expiring {
                    Task { @MainActor in onExpiration() }
                    return
                }
                // Keep activity alive until end() sets shouldStop = true
                while !stopLock.withLock({ $0 }) {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    func end() {
        shouldStop.withLock { $0 = true }
        activityTask?.cancel()
        activityTask = nil
    }
}
```

#### 1.2b UIHelpers.swift — App Icon Without UIKit

**Current:** `AppIconProvider` enum uses `UIImage(named:)` to dynamically look up the current app icon via CFBundleIcons, then wraps in `Image(uiImage:)`.

**Replacement:**
1. Add the default app icon to the asset catalog as a regular Image Set named `"AppIconDisplay"`
2. Replace `AppIconProvider.image` → `Image("AppIconDisplay")` lookup
3. Remove the `AppIconProvider` private enum entirely
4. Remove `#if canImport(UIKit) import UIKit #endif`

**Trade-off:** Loses dynamic alternate-icon detection. The displayed icon will always be the default. This is acceptable for the about/settings area where this image appears.

#### 1.2c AppViewModel+Helpers.swift — Remove UIKit Import

**Current:** `import UIKit` on line 4.
**Change:** Remove the import. BackgroundSessionKeeper no longer requires UIKit types.

---

### 1.3 Crash Fix — DataContainer.swift

**Current (line ~30):**
```swift
preconditionFailure("Failed to initialize fallback ModelContainer")
```

This terminates the app if both persistent AND in-memory ModelContainer fail. While extremely unlikely, a crash is unacceptable.

**Replacement:** Try once more with a bare-minimum default `ModelConfiguration()`, then if that fails, log a `.fault` and return the result of `try! ModelContainer(for: schema)` — this is the absolute last-ditch effort. If even this fails, the app has a fundamental system issue and crashing is acceptable, but we'll have logged the full error chain.

---

### 1.4 Error Handling Hardening

Replace ~20 critical `try?` instances with `do-catch` blocks that log the error via `Logger`. The pattern:

```swift
// Before (silent failure):
let result = try? await sshClient.execute(on: config, command: .services)

// After (logged failure):
do {
    let result = try await sshClient.execute(on: config, command: .services)
    // use result
} catch {
    Logger.ssh.error("Service fetch failed: \(error.localizedDescription, privacy: .public)")
    // appropriate recovery (set error state, retry, etc.)
}
```

**Files and approximate instance counts:**

| File | Critical `try?` | Recovery Pattern |
|------|-----------------|------------------|
| `RealSSHExecutor.swift` | ~5 | Log + throw wrapped error |
| `AppViewModel+Connection.swift` | ~3 | Log + set connectionState to .error |
| `AppViewModel+Polling.swift` | ~6 | Log + increment error counter |
| `AppViewModel+Helpers.swift` | ~2 | Log + fallback value |
| `AppViewModel+Services.swift` | ~5 | Log + set servicesError/dockerError |

**Leave benign `try?` alone:**
- `try? await Task.sleep` — cancellation is expected, not an error
- `try? await channel.close()` — best-effort cleanup, failure is non-critical
- `try? container.delete(model:)` — already deleting, cascade failure is tolerable

---

### 1.5 Performance

#### 1.5a MetricsStore.swift — CSV Export String Concatenation

**Current (lines 190-196):** `csv += "..."` repeated 7× per record in a loop. For 2,880 records this is O(n²) due to String copy-on-write.

**Replacement:**
```swift
let header = "Timestamp,CPU (%),Memory (%),Disk (%),Temperature (°C),Network RX,Network TX"
let rows = records.map { record -> String in
    let ts = formatter.string(from: record.timestamp)
    let cpu = String(format: "%.1f", record.cpuUsage)
    let mem = String(format: "%.1f", record.memoryUsage)
    let disk = String(format: "%.1f", record.diskUsage)
    let temp = record.cpuTemperature.map { String(format: "%.1f", $0) } ?? ""
    let rx = "\(record.networkRxBytes)"
    let tx = "\(record.networkTxBytes)"
    return "\(ts),\(cpu),\(mem),\(disk),\(temp),\(rx),\(tx)"
}
let csv = ([header] + rows).joined(separator: "\n")
```

This is O(n) — one pass to build rows, one pass to join.

#### 1.5b HistoryView.swift — File I/O Off Main Thread

**Current (lines 225-236):** `try csv.write(to: fileURL, ...)` runs synchronously in a view method.

**Replacement:** Wrap in `Task { }` and set a loading flag:
```swift
Task {
    isExporting = true
    defer { isExporting = false }
    let url = try await exportCSVInBackground(records)
    exportFileURL = url
    showShareSheet = true
}
```

---

### 1.6 Robustness

#### 1.6a SSH Output Size Limit

**File:** `RealSSHExecutor.swift`

Add a configurable max output buffer size (default 10MB). When the accumulated output exceeds this limit, truncate and append a warning marker:

```swift
private let maxOutputSize = 10 * 1024 * 1024 // 10MB

// In the output accumulation loop:
if output.utf8.count > maxOutputSize {
    output += "\n[NODEX: Output truncated at \(maxOutputSize / 1024 / 1024)MB]"
    break
}
```

This prevents memory exhaustion from commands like `cat /var/log/syslog` on large log files.

#### 1.6b ActiveConnection Cleanup

**File:** `RealSSHExecutor.swift` (lines 76-96)

Add proper cleanup to `ActiveConnection`:
```swift
private class ActiveConnection {
    // ... existing properties ...

    func close() async {
        connectionTask?.cancel()
        connectionTask = nil
        if let channel, channel.isActive {
            try? await channel.close().get()
        }
        channel = nil
    }

    deinit {
        // Best-effort synchronous close for GC cleanup
        channel?.close(promise: nil)
    }
}
```

---

## Phase 2: AppViewModel Decomposition

### 2.1 Extract PollingService

**New file:** `Nodex/Services/Polling/PollingService.swift`

**Purpose:** Own the poll loop lifecycle, timing, and delta-state tracking. AppViewModel subscribes to results.

**Moves from AppViewModel+Polling.swift:**
- `pollLoop()`, `pollOnce()`, `performPollOnce()`
- `configuredPollInterval`, `adjustedPollInterval`
- Delta state: `previousCPUSummary`, `previousNetDevRaw`, `previousDiskstatsRaw`
- Timing: `lastFastPollDate`, `lastSlowPollDate`, `lastPollInterval`
- Public IP: `publicIPTask`, `lastPublicIPUpdated`

**Interface:**
```swift
@MainActor
final class PollingService {
    struct FastPollResult: Sendable {
        let overview: SystemOverview
        let network: NetworkInfo
        let temperatures: [TemperatureReading]
        let cpuUsage: Double
        let latency: TimeInterval
    }

    struct SlowPollResult: Sendable {
        let volumes: [VolumeInfo]
        let addresses: [NetworkAddress]
        let routes: [NetworkRoute]
    }

    let monitoringService: MonitoringService

    func startPolling(server: HostConfig, interval: TimeInterval) -> AsyncStream<FastPollResult>
    func stopPolling()
    func pollOnce(server: HostConfig) async throws -> FastPollResult
    func fetchPublicIP() async -> String?
}
```

**AppViewModel+Polling.swift shrinks to:**
```swift
extension AppViewModel {
    func startPolling() {
        guard let config = hostConfig else { return }
        pollTask = Task {
            for await result in pollingService.startPolling(server: config, interval: configuredPollInterval) {
                guard selectedServerID == config.id else { break }
                applyPollResult(result)
            }
        }
    }

    private func applyPollResult(_ result: PollingService.FastPollResult) {
        self.overview = result.overview
        self.network = result.network
        self.temperatures = result.temperatures
        self.cpuHistory.append(result.cpuUsage)
        if cpuHistory.count > 360 { cpuHistory.removeFirst(cpuHistory.count - 360) }
        self.lastUpdated = Date()
        // etc.
    }
}
```

### 2.2 Extract ServerPersistenceStore

**New file:** `Nodex/Models/Stores/ServerPersistenceStore.swift`

**Purpose:** Own all server CRUD, persistence, and keychain migration logic.

**Moves from AppViewModel+Helpers.swift:**
- `loadServers()`, `saveServers()`
- `addServer()`, `deleteServer()`, `updateServer()`
- `normalizeKeychainIDsIfNeeded()`
- `toggleFavoriteServer()`, `isFavoriteServer()`, `favoriteServerIDs`
- SwiftData + UserDefaults fallback logic

**Interface:**
```swift
@MainActor
final class ServerPersistenceStore {
    private(set) var servers: [HostConfig] = []
    private(set) var favoriteServerIDs: Set<UUID> = []

    func setModelContext(_ context: ModelContext)
    func load()
    func save()
    func add(_ server: HostConfig) -> UUID
    func update(_ server: HostConfig)
    func delete(_ id: UUID) // handles Keychain + SwiftData + MetricsStore cleanup
    func toggleFavorite(_ id: UUID)
    func isFavorite(_ id: UUID) -> Bool
}
```

**AppViewModel+Helpers.swift shrinks by ~250 lines.** AppViewModel holds a reference to the store and forwards UI-visible `servers` / `favoriteServerIDs` from it.

---

## Out of Scope

- **No test suite created** (NDX-14) — would be a separate project
- **No VersionedSchema migration** (NDX-15) — current DataMigration.swift approach works
- **Subscription expiry mid-session** — design-level feature, not a bug fix
- **Alternate app icon detection** — minor UX loss accepted for UIKit removal
- **AppViewModel+Connection/Docker/Services decomposition** — could follow later using same pattern as PollingService

---

## Risks & Mitigations

| Risk | Mitigation |
|------|-----------|
| `performExpiringActivity` behaves differently from `beginBackgroundTask` | Build + test on device; verify background grace period still works |
| PollingService extraction introduces state sync bugs | Keep `@MainActor` isolation; build-verify after each extraction step |
| Error handling changes alter control flow | Each `try?` → `do-catch` change tested individually via build |
| SSH output truncation breaks parsing | Truncation marker is distinct from section markers; parsers won't confuse them |
