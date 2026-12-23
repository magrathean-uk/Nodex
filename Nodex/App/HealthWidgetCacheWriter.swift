import Foundation
import NodexCore
import os
#if canImport(WidgetKit)
import WidgetKit
#endif

/// App-only writer of the widget health cache (D104). Every update is a
/// read-modify-write inside this actor, so concurrent background and foreground callers
/// never lose each other's change. The file holds no names, hosts or credentials
/// (`HealthWidgetSnapshot`); a failed write is logged and swallowed, because a missing
/// widget refresh must never break the background check that triggered it.
actor HealthWidgetCacheWriter {
    static let shared = HealthWidgetCacheWriter()

    private let cache: HealthWidgetCache
    private let reload: @Sendable () -> Void
    /// Per server, when its row was last invalidated (removed by an edit, delete, opt-out, stale
    /// pruning or Reset App). Memory only: a check that began before that moment is stale and
    /// must not recreate the row, however late it reaches the writer.
    private var invalidatedAt: [UUID: Date] = [:]
    /// While a batch is open every write is still durable at once, but the widget reload is
    /// held back and requested once when the last batch ends.
    private var batchDepth = 0
    private var reloadPending = false

    init(
        cache: HealthWidgetCache = HealthWidgetCache(),
        reload: @escaping @Sendable () -> Void = HealthWidgetCacheWriter.reloadTimelines
    ) {
        self.cache = cache
        self.reload = reload
    }

    /// Adds or replaces the row for `row.serverID`. A row is ignored when its check is not newer
    /// than the server's last invalidation, or is older than the row already stored: a check that
    /// was queued behind an edit, delete or opt-out, or that finished after a newer one, is stale. A stored
    /// date ahead of the clock was written under a wrong date and turns nothing away.
    func upsert(row: HealthWidgetRow) {
        let now = Date()
        if let invalidated = invalidatedAt[row.serverID], row.checkedAt <= invalidated,
            !ClockPolicy.isAhead(invalidated, of: now) { return }
        update { snapshot in
            if let index = snapshot.rows.firstIndex(where: { $0.serverID == row.serverID }) {
                let stored = snapshot.rows[index]
                if ClockPolicy.isAhead(stored.checkedAt, of: now) {
                    snapshot.rows[index] = row
                    return
                }
                // A check that finished after a newer one must not roll the row back.
                guard stored.checkedAt <= row.checkedAt else { return }
                snapshot.rows[index] = row.keepingMeasuredTime(from: stored)
            } else {
                snapshot.rows.append(row)
            }
        }
    }

    /// After rules were added or changed: a check up to the given date of a server has not read all its rules, so
    /// its row is no full answer any more.
    func markPartial(checkedBy dates: [UUID: Date]) {
        update { snapshot in
            for (index, row) in snapshot.rows.enumerated() {
                if let date = dates[row.serverID], row.checkedAt <= date { snapshot.rows[index].partial = true }
            }
        }
    }

    /// Records how many servers are opted in, so the widget can tell "all checked" from
    /// "some never checked". A count only; no names.
    func setExpectedServerCount(_ count: Int) {
        let count = max(count, 0)
        update { $0.expectedServerCount = count }
    }

    /// Opens a batch: reloads are coalesced until the matching `endBatch()`. Writes made inside
    /// are durable straight away, so an interrupted batch loses nothing.
    func beginBatch() { batchDepth += 1 }

    /// Closes a batch and, once none is open, requests the one reload for everything written.
    /// Safe to call again: with nothing pending it does nothing.
    func endBatch() {
        batchDepth = max(batchDepth - 1, 0)
        if batchDepth == 0, reloadPending {
            reloadPending = false
            reload()
        }
    }

    private func requestReload() {
        if batchDepth > 0 { reloadPending = true } else { reload() }
    }

    /// Removes the rows and records `invalidatedAt` (the caller's current time) for each server.
    func removeRows(serverIDs: Set<UUID>, at invalidatedAt: Date = Date()) {
        for id in serverIDs { markInvalidated(id, at: invalidatedAt) }
        update { $0.rows.removeAll { serverIDs.contains($0.serverID) } }
    }

    /// Drops every row whose server is not in `serverIDs` and records `invalidatedAt` for each
    /// server dropped.
    func retainOnly(serverIDs: Set<UUID>, at invalidatedAt: Date = Date()) {
        update { snapshot in
            for row in snapshot.rows where !serverIDs.contains(row.serverID) {
                markInvalidated(row.serverID, at: invalidatedAt)
            }
            snapshot.rows.removeAll { !serverIDs.contains($0.serverID) }
            // Never expect more servers than the opted-in set that is kept.
            if let expected = snapshot.expectedServerCount, expected > serverIDs.count {
                snapshot.expectedServerCount = serverIDs.count
            }
        }
    }

    private func markInvalidated(_ id: UUID, at time: Date) {
        invalidatedAt[id] = max(time, invalidatedAt[id] ?? .distantPast)
    }

    @Sendable static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// An unreadable or unsupported file starts from an empty v1 snapshot. Nothing is
    /// written, and nothing reloaded, when the change leaves the content as it was, except
    /// that a file which is present but unusable is always replaced (D107): otherwise a
    /// change that equals the empty default would leave a corrupt file for the widget.
    private func update(removeFileOnFailure: Bool = false, _ change: (inout HealthWidgetSnapshot) -> Void) {
        guard let url = cache.fileURL else { return }
        let current = cache.load()
        let empty = HealthWidgetSnapshot(access: .unknown, rows: [])
        var next = current ?? empty
        change(&next)
        let unusable = current == nil && FileManager.default.fileExists(atPath: url.path)
        guard unusable || next != (current ?? empty) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try next.encode().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            let nsError = error as NSError
            Logger.store.error(
                "Widget health cache write failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            if removeFileOnFailure, (try? FileManager.default.removeItem(at: url)) != nil { requestReload() }
            return
        }
        requestReload()
    }
}
