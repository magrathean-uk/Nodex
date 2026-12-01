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
    private var lastAccessSequence = Int.min

    init(
        cache: HealthWidgetCache = HealthWidgetCache(),
        reload: @escaping @Sendable () -> Void = HealthWidgetCacheWriter.reloadTimelines
    ) {
        self.cache = cache
        self.reload = reload
    }

    /// Adds or replaces the row for `row.serverID`.
    func upsert(row: HealthWidgetRow) {
        update { snapshot in
            if let index = snapshot.rows.firstIndex(where: { $0.serverID == row.serverID }) {
                snapshot.rows[index] = row
            } else {
                snapshot.rows.append(row)
            }
        }
    }

    func removeRows(serverIDs: Set<UUID>) {
        update { $0.rows.removeAll { serverIDs.contains($0.serverID) } }
    }

    /// Drops every row whose server is not in `serverIDs`.
    func retainOnly(serverIDs: Set<UUID>) {
        update { $0.rows.removeAll { !serverIDs.contains($0.serverID) } }
    }

    /// `sequence` is the refresh generation that resolved `access`. Actor calls from two
    /// refreshes can run out of order, so a value older than the last one applied is dropped
    /// here rather than trusted to the caller. If the write fails, the cache file is removed
    /// unless the new access is `.lifetime`: the widget then reads unavailable instead of
    /// keeping a stale grant.
    func setAccess(_ access: HealthWidgetAccess, sequence: Int) {
        guard sequence >= lastAccessSequence else { return }
        lastAccessSequence = sequence
        update(removeFileOnFailure: access != .lifetime) { $0.access = access }
    }

    @Sendable static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// An unreadable or unsupported file starts from an empty v1 snapshot. Nothing is
    /// written, and nothing reloaded, when the change leaves the content as it was.
    private func update(removeFileOnFailure: Bool = false, _ change: (inout HealthWidgetSnapshot) -> Void) {
        guard let url = cache.fileURL else { return }
        let current = cache.load()
        let empty = HealthWidgetSnapshot(access: .unknown, rows: [])
        var next = current ?? empty
        change(&next)
        guard next != (current ?? empty) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try next.encode().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            let nsError = error as NSError
            Logger.store.error(
                "Widget health cache write failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            if removeFileOnFailure, (try? FileManager.default.removeItem(at: url)) != nil { reload() }
            return
        }
        reload()
    }
}
