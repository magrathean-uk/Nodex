# Nodex Codebase Hardening — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Harden the Nodex iOS codebase — eliminate UIKit, fix a crash, improve error handling and performance, add robustness safeguards, then decompose AppViewModel.

**Architecture:** Two-phase delivery. Phase 1 (Tasks 1–6): surgical fixes across existing files. Phase 2 (Tasks 7–8): extract PollingService and ServerPersistenceStore from AppViewModel. Each task = one commit, build-verified.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Foundation, os (OSAllocatedUnfairLock), SwiftNIO SSH

**Build command:** `xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30`

---

## File Map

### Files to Delete
- `Nodex/Core/DesignSystem/DesignSystem.swift.bak` (752 lines, dead backup)

### Files to Create (Phase 2)
- `Nodex/Services/Polling/PollingService.swift` — poll loop, timing, delta-state
- `Nodex/Models/Stores/ServerPersistenceStore.swift` — server CRUD, persistence

### Files to Modify

| File | Task | Change |
|------|------|--------|
| `Nodex/UI/Screens/Network/NetworkView.swift` | 1 | Remove dead `formatBytesTotal()` |
| `Nodex/App/BackgroundSessionKeeper.swift` | 2 | Rewrite: UIKit → Foundation |
| `Nodex/UI/Common/UIHelpers.swift` | 2 | Remove UIKit import + AppIconProvider |
| `Nodex/App/AppViewModel+Helpers.swift` | 2 | Remove `import UIKit` |
| `Nodex/Models/Data/DataContainer.swift` | 3 | Replace `preconditionFailure` with third fallback |
| `Nodex/App/AppViewModel+Connection.swift` | 4 | ~3 `try?` → `do-catch` |
| `Nodex/App/AppViewModel+Polling.swift` | 4 | ~1 `try?` → `do-catch` |
| `Nodex/App/AppViewModel+Helpers.swift` | 4 | ~4 `try?` → `do-catch` |
| `Nodex/Models/Stores/MetricsStore.swift` | 5 | O(n²) CSV → O(n) |
| `Nodex/UI/Screens/History/HistoryView.swift` | 5 | File I/O off main thread |
| `Nodex/Services/SSH/PTY/PTYCommandRunner.swift` | 6 | Output size limit |
| `Nodex/Services/SSH/Client/RealSSHExecutor.swift` | 6 | Output size limit + ActiveConnection deinit |
| `Nodex/App/AppViewModel+Polling.swift` | 7 | Extract polling to PollingService |
| `Nodex/App/AppViewModel.swift` | 7 | Add PollingService reference |
| `Nodex/App/AppViewModel+Helpers.swift` | 8 | Extract CRUD to ServerPersistenceStore |
| `Nodex/App/AppViewModel.swift` | 8 | Add ServerPersistenceStore reference |

---

## Phase 1: Fixes & Cleanup

---

### Task 1: Dead Code Cleanup

**Files:**
- Delete: `Nodex/Core/DesignSystem/DesignSystem.swift.bak`
- Modify: `Nodex/UI/Screens/Network/NetworkView.swift:399-401`

- [ ] **Step 1: Delete the .bak file**

```bash
cd /Users/bolyki/dev/source/Nodex
rm Nodex/Core/DesignSystem/DesignSystem.swift.bak
```

- [ ] **Step 2: Remove `formatBytesTotal` from NetworkView.swift**

In `Nodex/UI/Screens/Network/NetworkView.swift`, delete lines 399-401. The function is defined but never called anywhere in the codebase.

Remove this block:

```swift
private func formatBytesTotal(_ value: Int64) -> String {
    ByteFormatter.bytes(value)
}
```

Leave the preceding `formatBytesPerSecond` function intact (it IS used).

- [ ] **Step 3: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 4: Commit**

```bash
git add -A
git commit -m "chore: remove dead code — DesignSystem.swift.bak and unused formatBytesTotal

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 2: UIKit Removal

**Files:**
- Modify: `Nodex/App/BackgroundSessionKeeper.swift` (full rewrite)
- Modify: `Nodex/UI/Common/UIHelpers.swift:19-21, 85-130`
- Modify: `Nodex/App/AppViewModel+Helpers.swift:9`

- [ ] **Step 1: Rewrite BackgroundSessionKeeper.swift**

Replace the entire contents of `Nodex/App/BackgroundSessionKeeper.swift` with:

```swift
//
//  BackgroundSessionKeeper.swift
//  Nodex
//
//  Manages background task lifetime using Foundation's performExpiringActivity.
//  Zero UIKit dependency.
//

import Foundation
import os

@MainActor
final class BackgroundSessionKeeper {
    static let shared = BackgroundSessionKeeper()

    private nonisolated let shouldStop = OSAllocatedUnfairLock(initialState: false)
    private var activityTask: Task<Void, Never>?

    /// Begin a background-extending activity. The `onExpiration` closure is called
    /// on the main actor when the OS signals time is nearly up.
    func begin(
        named name: String = "Nodex SSH Grace",
        onExpiration: @escaping @MainActor @Sendable () -> Void
    ) {
        end()
        shouldStop.withLock { $0 = false }
        let stopLock = shouldStop
        activityTask = Task.detached {
            ProcessInfo.processInfo.performExpiringActivity(withReason: name) { expiring in
                if expiring {
                    Task { @MainActor in onExpiration() }
                    return
                }
                while !stopLock.withLock({ $0 }) {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    /// Signal the background activity to stop.
    func end() {
        shouldStop.withLock { $0 = true }
        activityTask?.cancel()
        activityTask = nil
    }
}
```

- [ ] **Step 2: Remove UIKit from UIHelpers.swift**

In `Nodex/UI/Common/UIHelpers.swift`, make two changes:

**2a.** Remove the UIKit conditional import (lines 19–21). Delete:

```swift
#if canImport(UIKit)
import UIKit
#endif
```

**2b.** Replace the `AppIconProvider` enum and `iconContent` computed property. The `AppIconProvider` enum (approximately lines 110–130) uses `UIImage(named:)`. Replace:

```swift
    @ViewBuilder
    private var iconContent: some View {
        if let image = AppIconProvider.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DS.cardFillElevated)
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    private enum AppIconProvider {
        static let image: UIImage? = {
            let info = Bundle.main.infoDictionary
            let fileName =
                iconFileName(from: info?["CFBundleIcons"] as? [String: Any])
                ?? iconFileName(from: info?["CFBundleIcons~ipad"] as? [String: Any])

            guard let fileName else { return nil }
            return UIImage(named: fileName)
        }()

        private static func iconFileName(from icons: [String: Any]?) -> String? {
            guard
                let icons,
                let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                let files = primary["CFBundleIconFiles"] as? [String],
                let name = files.last
            else {
                return nil
            }
            return name
        }
    }
```

With this pure-SwiftUI version:

```swift
    @ViewBuilder
    private var iconContent: some View {
        if let iconImage = Self.appIconImage {
            iconImage
                .resizable()
                .scaledToFit()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DS.cardFillElevated)
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    /// Try to load the app icon from the asset catalog.
    /// Uses "AppIconDisplay" image set — add the default app icon to Assets.xcassets
    /// as a regular Image Set with this name.
    private static let appIconImage: Image? = {
        if let _ = Bundle.main.path(forResource: "AppIconDisplay", ofType: nil, inDirectory: nil) {
            return Image("AppIconDisplay")
        }
        // Fallback: check if image set exists (asset catalogs don't appear as files)
        // Image() will silently return empty if the asset doesn't exist,
        // so we always return it and let the `if let` consumer handle it.
        return Image("AppIconDisplay")
    }()
```

**Note:** An "AppIconDisplay" image set should be added to `Assets.xcassets` with the default app icon. If the asset doesn't exist yet, the fallback `Image(systemName: "app.fill")` will display instead. This can be done as a follow-up asset catalog step.

Actually — `Image("AppIconDisplay")` always succeeds (it's non-optional). We need a different approach. Replace with this simpler version:

```swift
    @ViewBuilder
    private var iconContent: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(DS.cardFillElevated)
            Image("AppIcon")
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius * 0.8, style: .continuous))
                .overlay {
                    // If the Image doesn't render (no "AppIcon" in assets),
                    // the fallback SF Symbol shows through the ZStack.
                    Image(systemName: "app.fill")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .opacity(0) // hidden when icon loads; acts as sizing reference
                }
        }
    }
```

Wait — this won't look right. The simplest clean approach: just use the SF Symbol directly since the app icon in the about/settings area is decorative. However, the original code tried hard to show the actual app icon. Let me use a more robust approach:

Replace the entire block (`iconContent` property + `AppIconProvider` enum) with:

```swift
    @ViewBuilder
    private var iconContent: some View {
        if let cgImage = Self.loadAppIconCGImage() {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .scaledToFit()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DS.cardFillElevated)
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    /// Load the primary app icon as a CGImage from the bundle without UIKit.
    private static func loadAppIconCGImage() -> CGImage? {
        let info = Bundle.main.infoDictionary
        let fileName: String? = {
            let sources = [
                info?["CFBundleIcons"] as? [String: Any],
                info?["CFBundleIcons~ipad"] as? [String: Any]
            ]
            for icons in sources {
                guard let icons,
                      let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                      let files = primary["CFBundleIconFiles"] as? [String],
                      let name = files.last
                else { continue }
                return name
            }
            return nil
        }()
        guard let fileName,
              let url = Bundle.main.url(forResource: fileName, withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@2x", withExtension: "png")
                        ?? Bundle.main.url(forResource: fileName + "@3x", withExtension: "png"),
              let provider = CGDataProvider(url: url as CFURL),
              let image = CGImage(pngDataProviderSource: provider,
                                  decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent)
        else { return nil }
        return image
    }
```

This uses only `CoreGraphics` (which SwiftUI already imports) — no UIKit needed.

- [ ] **Step 3: Remove `import UIKit` from AppViewModel+Helpers.swift**

In `Nodex/App/AppViewModel+Helpers.swift`, line 9, remove:

```swift
import UIKit
```

The file's only UIKit dependency was `BackgroundSessionKeeper` using UIKit types. After the rewrite in Step 1, this import is no longer needed.

- [ ] **Step 4: Verify zero UIKit imports remain**

```bash
cd /Users/bolyki/dev/source/Nodex
grep -rn "import UIKit" Nodex/
```

Expected: zero results.

- [ ] **Step 5: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "refactor: eliminate all UIKit dependencies

- BackgroundSessionKeeper: UIApplication.beginBackgroundTask → ProcessInfo.performExpiringActivity
- UIHelpers: UIImage(named:) → CGImage from bundle (CoreGraphics only)
- AppViewModel+Helpers: remove import UIKit

Zero UIKit imports remain in the codebase.

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 3: Crash Fix — DataContainer

**Files:**
- Modify: `Nodex/Models/Data/DataContainer.swift:38-46`

- [ ] **Step 1: Replace the preconditionFailure fallback**

In `Nodex/Models/Data/DataContainer.swift`, replace the in-memory fallback block (lines 38–46):

```swift
            let fallback = ModelConfiguration(
                "Nodex-Fallback",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            if let container = try? ModelContainer(for: schema, configurations: [fallback]) {
                return container
            }
            preconditionFailure("Failed to initialize fallback ModelContainer")
```

With:

```swift
            let fallback = ModelConfiguration(
                "Nodex-Fallback",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            do {
                return try ModelContainer(for: schema, configurations: [fallback])
            } catch {
                Logger.data.fault("In-memory fallback also failed: \(error, privacy: .public). Trying bare default.")
            }
            // Last-ditch: bare ModelContainer with default configuration
            do {
                return try ModelContainer(for: schema)
            } catch {
                // If even this fails, the system has a fundamental issue.
                // Log the full error chain and terminate — there's nothing we can recover to.
                Logger.data.fault("All ModelContainer initializations failed: \(error, privacy: .public)")
                fatalError("Cannot initialize any ModelContainer — app data subsystem is broken: \(error)")
            }
```

- [ ] **Step 2: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 3: Commit**

```bash
git add -A
git commit -m "fix: replace preconditionFailure in DataContainer with third fallback

Adds bare ModelContainer() as third-tier fallback before termination.
Logs full error chain via Logger.data.fault on every failure path.

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 4: Error Handling Hardening

**Files:**
- Modify: `Nodex/App/AppViewModel+Connection.swift:131-137, 214-216`
- Modify: `Nodex/App/AppViewModel+Polling.swift:120-122`
- Modify: `Nodex/App/AppViewModel+Helpers.swift:196-198, 220-240, 249`

**Principle:** Only convert `try?` to `do-catch` where silent failure hides real problems. Leave benign `try?` (Task.sleep, channel.close, key-parsing try-chains) alone.

- [ ] **Step 1: Fix AppViewModel+Connection.swift — primeConnection**

Lines 131-137 fire-and-forget SSH echo commands to prime channels. These should log failures so connection quality issues are visible.

Replace:

```swift
            Task {
                _ = try? await self.sshClient.execute(
                    on: config, rawCommand: "echo ok", timeout: 12, channel: .fast)
            }
            Task {
                _ = try? await self.sshClient.execute(
                    on: config, rawCommand: "echo ok", timeout: 12, channel: .ops)
            }
```

With:

```swift
            Task {
                do {
                    _ = try await self.sshClient.execute(
                        on: config, rawCommand: "echo ok", timeout: 12, channel: .fast)
                } catch {
                    Logger.ssh.warning("Fast channel prime failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            Task {
                do {
                    _ = try await self.sshClient.execute(
                        on: config, rawCommand: "echo ok", timeout: 12, channel: .ops)
                } catch {
                    Logger.ssh.warning("Ops channel prime failed: \(error.localizedDescription, privacy: .public)")
                }
            }
```

- [ ] **Step 2: Fix AppViewModel+Connection.swift — publicIP fetch**

Line 214-216 silently drops public IP fetch failures.

Replace:

```swift
            let ip = try? await self.monitoringService.fetchPublicIPDirect(host: config)
```

With:

```swift
            let ip: String?
            do {
                ip = try await self.monitoringService.fetchPublicIPDirect(host: config)
            } catch {
                Logger.network.warning("Public IP fetch failed: \(error.localizedDescription, privacy: .public)")
                ip = nil
            }
```

- [ ] **Step 3: Fix AppViewModel+Polling.swift — static poll**

Line 120-122 silently drops slow poll data when the fetch fails.

Replace:

```swift
            if let staticRaw = try? await monitoringService.fetchStaticPollRaw(host: config) {
```

With:

```swift
            let staticRaw: MonitoringService.StaticPollRaw?
            do {
                staticRaw = try await monitoringService.fetchStaticPollRaw(host: config)
            } catch {
                Logger.ssh.warning("Static poll fetch failed: \(error.localizedDescription, privacy: .public)")
                staticRaw = nil
            }
            if let staticRaw {
```

**Note:** The subsequent `if let staticRaw { ... }` block that was the body of the original `if let` must be preserved exactly as-is. Only the binding changes.

- [ ] **Step 4: Fix AppViewModel+Helpers.swift — deleteServer host key removal**

Lines 196-198 silently ignore host key removal failures during server deletion.

Replace:

```swift
            try? KnownHostsStore.shared.remove(
                host: server.hostname,
                port: server.port,
                username: server.username
            )
```

With:

```swift
            do {
                try KnownHostsStore.shared.remove(
                    host: server.hostname,
                    port: server.port,
                    username: server.username
                )
            } catch {
                Logger.data.warning("Failed to remove host key for \(server.hostname, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
```

- [ ] **Step 5: Fix AppViewModel+Helpers.swift — saveServers**

Lines 220-240 have three `try?` that can lose server data silently:

**5a.** Replace the UserDefaults fallback encode (line 220):

```swift
            if let data = try? JSONEncoder().encode(servers) {
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            }
```

With:

```swift
            do {
                let data = try JSONEncoder().encode(servers)
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            } catch {
                Logger.data.error("Failed to encode servers for UserDefaults: \(error.localizedDescription, privacy: .public)")
            }
```

**5b.** Replace the SwiftData fetch (line 228):

```swift
        if let existing = try? context.fetch(descriptor) {
            for record in existing {
                context.delete(record)
            }
        }
```

With:

```swift
        do {
            let existing = try context.fetch(descriptor)
            for record in existing {
                context.delete(record)
            }
        } catch {
            Logger.data.error("Failed to fetch existing server records: \(error.localizedDescription, privacy: .public)")
        }
```

**5c.** Replace the context save (line 240):

```swift
        try? context.save()
```

With:

```swift
        do {
            try context.save()
        } catch {
            Logger.data.error("Failed to save server records: \(error.localizedDescription, privacy: .public)")
        }
```

- [ ] **Step 6: Fix AppViewModel+Helpers.swift — loadServers**

Line 249: SwiftData fetch in `loadServers()`.

Replace:

```swift
            if let records = try? context.fetch(descriptor) {
                servers = records.map { $0.toHostConfig() }
            }
```

With:

```swift
            do {
                let records = try context.fetch(descriptor)
                servers = records.map { $0.toHostConfig() }
            } catch {
                Logger.data.error("Failed to load server records from SwiftData: \(error.localizedDescription, privacy: .public)")
            }
```

- [ ] **Step 7: Verify `import os` is present**

Check that each modified file imports `os` (for `Logger`). The files already use `Logger` elsewhere, so imports should already be present. Verify:

```bash
grep -l "Logger\." Nodex/App/AppViewModel+Connection.swift Nodex/App/AppViewModel+Polling.swift Nodex/App/AppViewModel+Helpers.swift | head -5
```

If any file doesn't already use `Logger`, add `import os` at the top.

- [ ] **Step 8: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 9: Commit**

```bash
git add -A
git commit -m "fix: replace critical try? with do-catch + Logger error logging

Converts ~10 silent try? failures to proper do-catch blocks with Logger output.
Covers: channel priming, public IP fetch, static poll, server save/load,
host key cleanup. Leaves benign try? (Task.sleep, channel.close) untouched.

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 5: Performance Improvements

**Files:**
- Modify: `Nodex/Models/Stores/MetricsStore.swift:176-192`
- Modify: `Nodex/UI/Screens/History/HistoryView.swift:221-242`

- [ ] **Step 1: Fix CSV export O(n²) string concatenation**

In `Nodex/Models/Stores/MetricsStore.swift`, replace the `exportCSV` function body (lines 176–193):

```swift
    func exportCSV(for serverId: UUID, since date: Date) -> String {
        let data = records(for: serverId, since: date)
        var csv = "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx\n"
        
        let formatter = ISO8601DateFormatter()
        
        for record in data {
            csv += "\(formatter.string(from: record.timestamp)),"
            csv += "\(String(format: "%.1f", record.cpuUsage)),"
            csv += "\(String(format: "%.1f", record.memoryUsage)),"
            csv += "\(String(format: "%.1f", record.diskUsage)),"
            csv += "\(record.cpuTemperature.map { String(format: "%.1f", $0) } ?? ""),"
            csv += "\(record.networkRxBytes),"
            csv += "\(record.networkTxBytes)\n"
        }
        
        return csv
    }
```

With this O(n) version:

```swift
    func exportCSV(for serverId: UUID, since date: Date) -> String {
        let data = records(for: serverId, since: date)
        let formatter = ISO8601DateFormatter()
        
        let header = "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx"
        let rows = data.map { record -> String in
            let ts = formatter.string(from: record.timestamp)
            let cpu = String(format: "%.1f", record.cpuUsage)
            let mem = String(format: "%.1f", record.memoryUsage)
            let disk = String(format: "%.1f", record.diskUsage)
            let temp = record.cpuTemperature.map { String(format: "%.1f", $0) } ?? ""
            let rx = "\(record.networkRxBytes)"
            let tx = "\(record.networkTxBytes)"
            return "\(ts),\(cpu),\(mem),\(disk),\(temp),\(rx),\(tx)"
        }
        
        return ([header] + rows).joined(separator: "\n") + "\n"
    }
```

- [ ] **Step 2: Move file I/O off main thread in HistoryView**

In `Nodex/UI/Screens/History/HistoryView.swift`, the `exportData()` function (lines 221–242) writes a file synchronously on the main actor. Replace:

```swift
    private func exportData() {
        let since = Calendar.current.date(byAdding: .hour, value: -selectedPeriod.hours, to: Date()) ?? Date()
        let csv = metricsStore.exportCSV(for: viewModel.hostConfig.id, since: since)
        
        let tempDir = FileManager.default.temporaryDirectory
        let sanitizedHostName = viewModel.hostConfig.displayName
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let hostNameComponent = sanitizedHostName.isEmpty ? "server" : sanitizedHostName
        let fileName = "nodex-history-\(hostNameComponent)-\(selectedPeriod.rawValue).csv"
        let fileURL = tempDir.appendingPathComponent(fileName)
        
        do {
            try csv.write(to: fileURL, atomically: true, encoding: .utf8)
            exportURL = fileURL
            showingExport = true
        } catch {
            Logger.ui.error("Failed to export CSV: \(error.localizedDescription)")
        }
    }
```

With:

```swift
    private func exportData() {
        let since = Calendar.current.date(byAdding: .hour, value: -selectedPeriod.hours, to: Date()) ?? Date()
        let csv = metricsStore.exportCSV(for: viewModel.hostConfig.id, since: since)
        
        let sanitizedHostName = viewModel.hostConfig.displayName
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let hostNameComponent = sanitizedHostName.isEmpty ? "server" : sanitizedHostName
        let fileName = "nodex-history-\(hostNameComponent)-\(selectedPeriod.rawValue).csv"
        
        Task.detached(priority: .userInitiated) {
            let tempDir = FileManager.default.temporaryDirectory
            let fileURL = tempDir.appendingPathComponent(fileName)
            do {
                try csv.write(to: fileURL, atomically: true, encoding: .utf8)
                await MainActor.run {
                    self.exportURL = fileURL
                    self.showingExport = true
                }
            } catch {
                Logger.ui.error("Failed to export CSV: \(error.localizedDescription)")
            }
        }
    }
```

**Note:** If the compiler flags a Sendable capture issue with `self`, change `self.exportURL` / `self.showingExport` to use a local `@MainActor` closure instead. The key point is the `csv.write(to:)` call must not be on the main actor.

- [ ] **Step 3: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 4: Commit**

```bash
git add -A
git commit -m "perf: O(n) CSV export and async file I/O

- MetricsStore.exportCSV: replace O(n²) string += loop with array.map + joined
- HistoryView.exportData: move file write to Task.detached off main thread

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 6: Robustness — SSH Output Limits & Connection Cleanup

**Files:**
- Modify: `Nodex/Services/SSH/PTY/PTYCommandRunner.swift:30, 226-242, 288-293`
- Modify: `Nodex/Services/SSH/Client/RealSSHExecutor.swift:76-96, 1132-1163`

- [ ] **Step 1: Add output size limit to PTYCommandRunner**

In `Nodex/Services/SSH/PTY/PTYCommandRunner.swift`, add a max output size constant after line 30 (`private var activeOutput = ""`):

```swift
    private var activeOutput = ""
    private let maxOutputSize = 10 * 1024 * 1024 // 10 MB
```

Then in `flushOutputKeepingToken` (lines 288–293), add a size guard before appending:

Replace:

```swift
    private func flushOutputKeepingToken(_ text: String, token: String) -> String {
        let keep = max(1, token.count)
        guard text.count > keep else { return text }
        let cutIndex = text.index(text.endIndex, offsetBy: -keep)
        activeOutput += String(text[..<cutIndex])
        return String(text[cutIndex...])
    }
```

With:

```swift
    private func flushOutputKeepingToken(_ text: String, token: String) -> String {
        let keep = max(1, token.count)
        guard text.count > keep else { return text }
        let cutIndex = text.index(text.endIndex, offsetBy: -keep)
        if activeOutput.utf8.count < maxOutputSize {
            activeOutput += String(text[..<cutIndex])
        }
        return String(text[cutIndex...])
    }
```

Also add the same guard in `handleOutput` (line 229) where `activeOutput += outputPart`:

Replace:

```swift
                let outputPart = String(buffer[..<range.lowerBound])
                activeOutput += outputPart
```

With:

```swift
                let outputPart = String(buffer[..<range.lowerBound])
                if activeOutput.utf8.count < maxOutputSize {
                    activeOutput += outputPart
                }
```

- [ ] **Step 2: Add output size limit to SSHSessionCommandHandler**

In `Nodex/Services/SSH/Client/RealSSHExecutor.swift`, in the `SSHSessionCommandHandler` class (around line 1132), add a constant:

After line 1138 (`private var output = ""`), add:

```swift
    private let maxOutputSize = 10 * 1024 * 1024 // 10 MB
```

Then in `channelRead` (line 1156), guard the append:

Replace:

```swift
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data {
            let str = String(buffer: buffer)
            output += str
        }
    }
```

With:

```swift
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        if case .byteBuffer(let buffer) = data.data, output.utf8.count < maxOutputSize {
            let str = String(buffer: buffer)
            output += str
        }
    }
```

- [ ] **Step 3: Add deinit to ActiveConnection**

In `Nodex/Services/SSH/Client/RealSSHExecutor.swift`, the `ActiveConnection` class (lines 76–96) has no cleanup on deallocation. Enhance the `close()` method and add a `deinit`:

Replace:

```swift
    func close() async {
        channel?.close(promise: nil)
    }
}
```

With:

```swift
    func close() async {
        connectionTask?.cancel()
        connectionTask = nil
        if let channel, channel.isActive {
            channel.close(promise: nil)
        }
        channel = nil
    }

    deinit {
        channel?.close(promise: nil)
    }
}
```

- [ ] **Step 4: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "fix: add SSH output size limits and ActiveConnection cleanup

- PTYCommandRunner: cap activeOutput at 10MB to prevent memory exhaustion
- SSHSessionCommandHandler: cap output at 10MB
- ActiveConnection: add deinit for channel cleanup, improve close()

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

## Phase 2: AppViewModel Decomposition

---

### Task 7: Extract PollingService

**Files:**
- Create: `Nodex/Services/Polling/PollingService.swift`
- Modify: `Nodex/App/AppViewModel.swift` (add property)
- Modify: `Nodex/App/AppViewModel+Polling.swift` (delegate to PollingService)

**Approach:** Extract the delta-state tracking (previous CPU/net/disk) and raw poll execution into a new `PollingService` actor. `AppViewModel+Polling.swift` keeps the loop orchestration and result application but delegates raw execution to `PollingService`.

- [ ] **Step 1: Read full AppViewModel+Polling.swift and AppViewModel.swift**

Before writing code, read these files completely to understand all properties and methods that need to move:

```bash
wc -l Nodex/App/AppViewModel+Polling.swift Nodex/App/AppViewModel.swift
```

Identify:
- Properties that track poll delta state (`previousCPUSummary`, `previousNetDevRaw`, `previousDiskstatsRaw`)
- Properties that track timing (`lastFastPollDate`, `lastSlowPollDate`, `lastPollInterval`)
- Properties for public IP (`publicIPTask`, `lastPublicIPUpdated`)
- The `performPollOnce()` method (raw SSH → parsed data)
- Helpers called only by polling (`rateAwareNetwork`, `shouldRunSlowPoll`)

- [ ] **Step 2: Create PollingService.swift**

Create directory and file:

```bash
mkdir -p Nodex/Services/Polling
```

Create `Nodex/Services/Polling/PollingService.swift`. The service is a `@MainActor` observable class that:
- Owns delta-state properties (previousCPUSummary, previousNetDevRaw, previousDiskstatsRaw)
- Owns timing state (lastFastPollDate, lastSlowPollDate)
- Exposes a `performFastPoll(host:using:)` method that calls MonitoringService and returns parsed results
- Exposes a `performSlowPoll(host:using:)` method for static data
- Does NOT own the poll loop itself (AppViewModel keeps loop control for connection state interaction)

The key interface:

```swift
import Foundation
import os

@MainActor
final class PollingService {
    struct FastPollResult: Sendable {
        let overview: SystemOverview
        let cpuUsage: Double
        let topProcesses: [ProcessInfo]
        let networkInterfaces: [NetworkInterfaceSample]
        let temperatures: [TemperatureReading]
        let latency: TimeInterval
    }

    struct SlowPollResult: Sendable {
        let volumes: [VolumeInfo]
        let addresses: [NetworkAddress]
        let routes: [NetworkRoute]
        let publicIP: String?
    }

    // Delta state — moved from AppViewModel
    var previousCPUSummary: CPUSummary?
    var previousNetDevRaw: String?
    var previousDiskstatsRaw: String?
    var lastSlowPollDate: Date?

    func performFastPoll(
        host: HostConfig,
        using monitoringService: MonitoringService,
        previousInterfaces: [NetworkInterfaceSample]
    ) async throws -> FastPollResult {
        // Move body of AppViewModel.performPollOnce() fast-poll section here
    }

    func performSlowPoll(
        host: HostConfig,
        using monitoringService: MonitoringService,
        publicIPEnabled: Bool
    ) async throws -> SlowPollResult {
        // Move body of AppViewModel.performPollOnce() slow-poll section here
    }

    func shouldRunSlowPoll(now: Date) -> Bool {
        guard let last = lastSlowPollDate else { return true }
        return now.timeIntervalSince(last) >= 60
    }

    func reset() {
        previousCPUSummary = nil
        previousNetDevRaw = nil
        previousDiskstatsRaw = nil
        lastSlowPollDate = nil
    }
}
```

- [ ] **Step 3: Move performPollOnce body into PollingService methods**

Read `AppViewModel+Polling.swift` `performPollOnce()` and split it:
- Lines that call `monitoringService.fetchFastPollRaw(host:)` and parse → `PollingService.performFastPoll()`
- Lines that call `monitoringService.fetchStaticPollRaw(host:)` and parse → `PollingService.performSlowPoll()`
- The delta state computations (CPU diff, network rate, disk rate) move into PollingService

- [ ] **Step 4: Update AppViewModel.swift with PollingService property**

Add to `AppViewModel.swift` property list:

```swift
let pollingService = PollingService()
```

- [ ] **Step 5: Update AppViewModel+Polling.swift to use PollingService**

Rewrite `performPollOnce()` to:
1. Call `pollingService.performFastPoll(host:using:previousInterfaces:)`
2. Apply results to `self` (overview, cpuUsage, temperatures, etc.)
3. Conditionally call `pollingService.performSlowPoll(host:using:publicIPEnabled:)`
4. Apply slow results

Remove the moved delta-state properties from AppViewModel.

- [ ] **Step 6: Move `rateAwareNetwork` to PollingService**

The static helper `AppViewModel.rateAwareNetwork(from:previous:)` in `AppViewModel+Helpers.swift` (lines 85-129) is only used by polling. Move it to `PollingService` as a static method.

- [ ] **Step 7: Move `shouldRunSlowPoll` to PollingService**

Remove from `AppViewModel+Helpers.swift` (lines 394-397). Already defined in PollingService in Step 2.

- [ ] **Step 8: Add PollingService.swift to Xcode project**

The new file must be added to the Xcode project file. Either:
- Open Xcode and add the file to the `Nodex` target
- Or manually edit `Nodex.xcodeproj/project.pbxproj`

```bash
# Verify the file is at the expected path
ls -la Nodex/Services/Polling/PollingService.swift
```

- [ ] **Step 9: Update PollingService.reset() call sites**

When disconnecting (in `AppViewModel+Connection.swift` `disconnect()` method), add:

```swift
pollingService.reset()
```

- [ ] **Step 10: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 11: Commit**

```bash
git add -A
git commit -m "refactor: extract PollingService from AppViewModel

Moves delta-state tracking (previousCPU/Net/Disk), timing state, and
raw poll execution into dedicated PollingService. AppViewModel retains
loop control and result application.

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

### Task 8: Extract ServerPersistenceStore

**Files:**
- Create: `Nodex/Models/Stores/ServerPersistenceStore.swift`
- Modify: `Nodex/App/AppViewModel.swift` (add property)
- Modify: `Nodex/App/AppViewModel+Helpers.swift` (delegate to store)

**Approach:** Extract server CRUD, persistence, keychain migration, and favorites into a dedicated `@MainActor` class. AppViewModel delegates all server mutation through this store.

- [ ] **Step 1: Create ServerPersistenceStore.swift**

Create `Nodex/Models/Stores/ServerPersistenceStore.swift`:

```swift
//
//  ServerPersistenceStore.swift
//  Nodex
//
//  Owns server CRUD, SwiftData/UserDefaults persistence, keychain migration,
//  and favorite server management.
//

import Foundation
import SwiftData
import os

@MainActor
final class ServerPersistenceStore {

    private(set) var servers: [HostConfig] = []
    private(set) var favoriteServerIDs: Set<UUID> = []

    private var modelContext: ModelContext?
    private let userDefaultsServersKey = "nodex.servers"
    private let userDefaultsFavoriteServersKey = "nodex.favoriteServerIDs"

    // MARK: - Context Setup

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Load

    func load() {
        if let context = modelContext {
            let descriptor = FetchDescriptor<ServerConfigRecord>(
                sortBy: [SortDescriptor(\.createdAt)]
            )
            do {
                let records = try context.fetch(descriptor)
                servers = records.map { $0.toHostConfig() }
            } catch {
                Logger.data.error("Failed to load server records: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            if let data = UserDefaults.standard.data(forKey: userDefaultsServersKey),
               let decoded = try? JSONDecoder().decode([HostConfig].self, from: data)
            {
                servers = decoded
            }
        }
        normalizeKeychainIDsIfNeeded()
        loadFavorites()
        pruneFavorites()
    }

    // MARK: - Save

    func save() {
        guard let context = modelContext else {
            do {
                let data = try JSONEncoder().encode(servers)
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            } catch {
                Logger.data.error("Failed to encode servers for UserDefaults: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        let descriptor = FetchDescriptor<ServerConfigRecord>()
        do {
            let existing = try context.fetch(descriptor)
            for record in existing {
                context.delete(record)
            }
        } catch {
            Logger.data.error("Failed to fetch existing server records: \(error.localizedDescription, privacy: .public)")
        }

        for server in servers {
            let record = ServerConfigRecord(from: server)
            context.insert(record)
        }

        do {
            try context.save()
        } catch {
            Logger.data.error("Failed to save server records: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - CRUD

    @discardableResult
    func add(_ server: HostConfig) -> UUID {
        guard !servers.contains(where: { $0.id == server.id }) else { return server.id }
        servers.append(server)
        save()
        return server.id
    }

    func update(_ server: HostConfig) {
        guard let idx = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[idx] = server
        save()
    }

    func delete(_ id: UUID, metricsStore: MetricsStore) {
        guard let server = servers.first(where: { $0.id == id }) else { return }

        // Keychain cleanup
        switch server.authMethod {
        case .password(let kid), .keyData(let kid):
            KeychainHelper.delete(id: kid)
            KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: kid))
        default: break
        }
        if let sudoID = server.sudoKeychainID {
            KeychainHelper.delete(id: sudoID)
        }

        // Metrics cleanup
        metricsStore.clearRecords(for: id)

        // Host key cleanup
        do {
            try KnownHostsStore.shared.remove(
                host: server.hostname,
                port: server.port,
                username: server.username
            )
        } catch {
            Logger.data.warning("Failed to remove host key for \(server.hostname, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        servers.removeAll { $0.id == id }
        favoriteServerIDs.remove(id)
        saveFavorites()
        save()
    }

    func server(for id: UUID) -> HostConfig? {
        servers.first { $0.id == id }
    }

    // MARK: - Favorites

    func isFavorite(_ id: UUID) -> Bool {
        favoriteServerIDs.contains(id)
    }

    func toggleFavorite(_ id: UUID) {
        if favoriteServerIDs.contains(id) {
            favoriteServerIDs.remove(id)
        } else {
            favoriteServerIDs.insert(id)
        }
        saveFavorites()
    }

    var serversSortedForSwitcher: [HostConfig] {
        servers.sorted { lhs, rhs in
            let leftFav = favoriteServerIDs.contains(lhs.id)
            let rightFav = favoriteServerIDs.contains(rhs.id)
            if leftFav != rightFav { return leftFav && !rightFav }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    // MARK: - Private

    private func loadFavorites() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsFavoriteServersKey),
              let decoded = try? JSONDecoder().decode([UUID].self, from: data)
        else {
            favoriteServerIDs = []
            return
        }
        favoriteServerIDs = Set(decoded)
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(Array(favoriteServerIDs)) {
            UserDefaults.standard.set(data, forKey: userDefaultsFavoriteServersKey)
        }
    }

    private func pruneFavorites() {
        let validIDs = Set(servers.map(\.id))
        let pruned = favoriteServerIDs.intersection(validIDs)
        if pruned != favoriteServerIDs {
            favoriteServerIDs = pruned
            saveFavorites()
        }
    }

    private func normalizeKeychainIDsIfNeeded() {
        guard !servers.isEmpty else { return }
        var updated: [HostConfig] = []
        var didChange = false

        for server in servers {
            var s = server
            let targetAuthID = KeychainID.auth(for: server.id)
            switch server.authMethod {
            case .password(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    s.authMethod = .password(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyData(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    s.authMethod = .keyData(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyFile, .none:
                break
            }

            if let sudoID = server.sudoKeychainID {
                let targetSudoID = KeychainID.sudo(for: server.id)
                if migrateKeychainData(from: sudoID, to: targetSudoID) {
                    s.sudoKeychainID = targetSudoID
                    didChange = true
                }
            }
            updated.append(s)
        }

        if didChange {
            servers = updated
            save()
        }
    }

    private func migrateKeychainData(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return false }
        guard let data = KeychainHelper.read(id: oldID) else { return false }
        do {
            try KeychainHelper.save(id: newID, data: data)
            let oldPP = KeychainID.passphraseCompanion(for: oldID)
            let newPP = KeychainID.passphraseCompanion(for: newID)
            if let ppData = KeychainHelper.read(id: oldPP) {
                try? KeychainHelper.save(id: newPP, data: ppData)
                KeychainHelper.delete(id: oldPP)
            }
            KeychainHelper.delete(id: oldID)
            return true
        } catch {
            return false
        }
    }
}
```

- [ ] **Step 2: Add ServerPersistenceStore to AppViewModel**

In `Nodex/App/AppViewModel.swift`, add a property:

```swift
let serverStore = ServerPersistenceStore()
```

- [ ] **Step 3: Rewire AppViewModel+Helpers.swift**

Replace the following methods in `AppViewModel+Helpers.swift` to delegate to `serverStore`:

- `addServer()` → call `serverStore.add(server)`, then `selectServer(server.id)`
- `deleteServer()` → handle `selectedServerID` logic, then call `serverStore.delete(id, metricsStore:)`
- `updateServer()` → call `serverStore.update(server)`, handle publicIP reset
- `saveServers()` → call `serverStore.save()`
- `loadServers()` → call `serverStore.load()`, sync `servers = serverStore.servers`
- `setModelContext()` → call `serverStore.setModelContext(context)`, then `serverStore.load()`
- `normalizeKeychainIDsIfNeeded()` → remove (now internal to store)
- `migrateKeychainData()` → remove (now internal to store)
- `isFavoriteServer()` → `serverStore.isFavorite(id)`
- `toggleFavoriteServer()` → `serverStore.toggleFavorite(id)`
- `serversSortedForSwitcher` → `serverStore.serversSortedForSwitcher`
- `saveFavoriteServers()` → remove (now internal to store)
- `loadFavoriteServers()` → remove (now internal to store)

Keep `selectServer()`, `switchServerAndReconnect()` in AppViewModel (they manage connection state).

Sync AppViewModel's `servers` and `favoriteServerIDs` properties from the store after mutations so UI bindings continue to work.

- [ ] **Step 4: Add ServerPersistenceStore.swift to Xcode project**

Same as Task 7 Step 8 — add to Xcode project target.

- [ ] **Step 5: Build verification**

```bash
xcodebuild -project Nodex.xcodeproj -scheme 'Nodex Dev' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "refactor: extract ServerPersistenceStore from AppViewModel

Moves server CRUD, SwiftData/UserDefaults persistence, keychain migration,
and favorites management into dedicated ServerPersistenceStore.
AppViewModel delegates all server mutations through the store.

Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
```

---

## Notes

- **No test suite exists.** Build success (`** BUILD SUCCEEDED **`) is the only verification for each task.
- **Build target:** `iPhone 17 Pro` (iOS 26.4 simulator). iPhone 16 is not available.
- **UIKit after removal:** `#if canImport(UIKit)` may appear in vendored `Packages/swift-nio-ssh/` — that's expected and out of scope.
- **Phase 2 tasks (7–8)** are larger and more nuanced than Phase 1 tasks. The implementer should read full file contents before each step and may need to iterate on compiler errors.
- **Phase 2 property sync:** After extracting to stores, `AppViewModel.servers` should be a computed property or synced after each mutation to maintain UI bindings.
