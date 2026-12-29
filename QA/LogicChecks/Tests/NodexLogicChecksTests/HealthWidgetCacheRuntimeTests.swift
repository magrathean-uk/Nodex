import Foundation
import Testing

/// Real-code checks for the widget cache reader and writer (lane F slice F2, D104).
/// Both sources are compiled and run by `SourceHarness` against a temporary file with a
/// recording reload closure; nothing here copies the production logic.
struct HealthWidgetCacheRuntimeTests {
    private static let readerFile = "Nodex/Shared/HealthWidgetCache.swift"
    private static let writerFiles = [
        "Nodex/Shared/HealthWidgetCache.swift",
        "Nodex/App/HealthWidgetCacheWriter.swift",
        "Nodex/Core/Utils/Logging.swift",
    ]

    /// Runs `body` with `url` (the cache file in a fresh temporary directory), `cache`, `writer`,
    /// `reloads` (count of reload closure calls) and `row(...)` / `check(...)` helpers.
    /// Prints "FAIL ..." for a broken expectation and "done" at the end.
    private func runWriter(_ body: String) throws -> String {
        let program = """
            import Foundation
            import NodexCore
            let url = harnessDirectory.appendingPathComponent("health-widget.json")
            final class Reloads: @unchecked Sendable {
                private let lock = NSLock()
                private var n = 0
                func bump() { lock.lock(); n += 1; lock.unlock() }
                var count: Int { lock.lock(); defer { lock.unlock() }; return n }
            }
            let reloads = Reloads()
            let cache = HealthWidgetCache(fileURL: url)
            let writer = HealthWidgetCacheWriter(cache: cache, reload: { reloads.bump() })
            func row(_ id: UUID, _ status: HealthWidgetStatus = .clear, at: TimeInterval = 1_000, partial: Bool = false)
                -> HealthWidgetRow
            {
                HealthWidgetRow(serverID: id, checkedAt: Date(timeIntervalSinceReferenceDate: at), status: status, partial: partial)
            }
            func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL \\(message)") } }
            func ids(_ s: HealthWidgetSnapshot?) -> Set<UUID> { Set((s?.rows ?? []).map(\\.serverID)) }
            \(body)
            print("done")
            """
        let output = try SourceHarness.run(sourceFiles: Self.writerFiles, program: program, linkNodexCore: true)
        #expect(!output.contains("FAIL"), "\(output)")
        #expect(output.contains("done"), "\(output)")
        return output
    }

    @Test func upsertThenLoadReplacesTheSameServerAndKeepsOthers() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID()
            check(cache.load() == nil, "missing file reads as nil")
            await writer.upsert(row: row(a, .warning))
            check(reloads.count == 1, "first write reloads once")
            check(cache.load()?.rows == [row(a, .warning)], "upsert then load")
            check(cache.load()?.access == .unknown, "new file starts with unknown access")
            await writer.upsert(row: row(b, .critical, partial: true))
            await writer.upsert(row: row(a, .clear, at: 2_000))
            let snap = cache.load()
            check(snap?.rows.count == 2, "same server replaced, not duplicated")
            check(snap?.rows.first(where: { $0.serverID == a }) == row(a, .clear, at: 2_000), "replacement wins")
            check(snap?.rows.first(where: { $0.serverID == b }) == row(b, .critical, partial: true), "other row kept")
            check(reloads.count == 3, "each changing write reloads")
            """)
    }

    @Test func removeAndRetainOnlyDropRowsAndPreserveLegacyCacheField() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID(), c = UUID()
            // An empty cache starts with unknown access, so only another value shows that it is kept.
            try HealthWidgetSnapshot(access: .lifetime, rows: []).encode().write(to: url)
            for id in [a, b, c] { await writer.upsert(row: row(id)) }
            check(cache.load()?.access == .lifetime, "an upsert preserves the legacy cache field")
            await writer.removeRows(serverIDs: [b, UUID()])
            check(ids(cache.load()) == [a, c], "removeRows removes only the named rows")
            await writer.retainOnly(serverIDs: [c, UUID()])
            check(ids(cache.load()) == [c], "retainOnly drops everything else")
            check(cache.load()?.access == .lifetime, "row changes preserve the legacy cache field")
            await writer.retainOnly(serverIDs: [])
            check(cache.load()?.rows.isEmpty == true, "retainOnly empty clears rows")
            check(cache.load()?.access == .lifetime, "the legacy cache field survives an emptied cache")
            """)
    }

    /// F3 fix round (finding 1 and the overlap): the real writer refuses a row that is stale at commit
    /// time, whatever order the callers' tasks reach the actor in.
    @Test func staleRowsAreRefusedAtCommitTime() throws {
        _ = try runWriter("""
            func at(_ t: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: t) }
            let a = UUID(), b = UUID(), c = UUID()
            // (a) a check that began at 1_000 reaches the writer after the row was invalidated at 2_000.
            await writer.removeRows(serverIDs: [a], at: at(2_000))
            await writer.upsert(row: row(a, .critical, at: 1_000))
            check(cache.load() == nil, "(a) a stale upsert after removeRows leaves no row")
            await writer.upsert(row: row(a, .critical, at: 2_000))
            check(cache.load() == nil, "(a) a check at the invalidation instant is not after it")
            // (a2) the same through retainOnly, for the servers it drops only.
            await writer.upsert(row: row(b, .warning, at: 3_000))
            await writer.upsert(row: row(c, .warning, at: 3_000))
            await writer.retainOnly(serverIDs: [c], at: at(4_000))
            await writer.upsert(row: row(b, .critical, at: 3_500))
            check(ids(cache.load()) == [c], "(a2) a stale upsert after retainOnly leaves no row for the dropped server")
            await writer.upsert(row: row(c, .clear, at: 3_500))
            check(cache.load()?.rows == [row(c, .clear, at: 3_500)], "(a2) a server retainOnly kept is not invalidated")
            // (b) an older check never overwrites a newer stored row.
            let d = UUID()
            await writer.upsert(row: row(d, .clear, at: 6_000))
            await writer.upsert(row: row(d, .critical, at: 5_000))
            check(cache.load()?.rows.first(where: { $0.serverID == d }) == row(d, .clear, at: 6_000), "(b) older upsert keeps the newer row")
            // (c) a later check, after an invalidation, is accepted again.
            await writer.removeRows(serverIDs: [d], at: at(7_000))
            await writer.upsert(row: row(d, .warning, at: 7_500))
            check(cache.load()?.rows.first(where: { $0.serverID == d }) == row(d, .warning, at: 7_500), "(c) a later check is accepted")
            await writer.upsert(row: row(a, .info, at: 9_000))
            check(cache.load()?.rows.first(where: { $0.serverID == a }) == row(a, .info, at: 9_000), "(c) a re-checked server returns")
            // An earlier invalidation never moves the mark backwards.
            await writer.removeRows(serverIDs: [a], at: at(10_000))
            await writer.removeRows(serverIDs: [a], at: at(8_000))
            await writer.upsert(row: row(a, .info, at: 9_500))
            check(cache.load()?.rows.contains(where: { $0.serverID == a }) == false, "the later invalidation mark stands")
            """)
    }

    /// A row written while the clock was days ahead must not turn away the checks made after it was corrected.
    @Test func aRowDatedAheadOfTheClockGivesWay() throws {
        _ = try runWriter("""
            let a = UUID()
            let now = Date().timeIntervalSinceReferenceDate
            await writer.upsert(row: row(a, .clear, at: now + 2 * 86_400))
            await writer.upsert(row: row(a, .unreachable, at: now))
            check(cache.load()?.rows == [row(a, .unreachable, at: now)], "a check made now replaces the row from the future")
            await writer.removeRows(serverIDs: [a], at: Date().addingTimeInterval(2 * 86_400))
            await writer.upsert(row: row(a, .warning, at: now + 1))
            check(cache.load()?.rows == [row(a, .warning, at: now + 1)], "nor does an invalidation from the future block it")
            """)
    }

    /// A rule was added after the check of `a`, so its row is no full answer; a later check of `b` read it.
    @Test func aRowOlderThanTheRulesIsPartial() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID()
            await writer.upsert(row: row(a, .clear, at: 1_000))
            await writer.upsert(row: row(b, .clear, at: 3_000))
            let changed = Date(timeIntervalSinceReferenceDate: 2_000)
            let before = reloads.count
            await writer.markPartial(checkedBy: [a: changed, b: changed, UUID(): changed])
            check(cache.load()?.rows == [row(a, .clear, at: 1_000, partial: true), row(b, .clear, at: 3_000)], "only the older row")
            check(reloads.count == before + 1, "the widget shows it at once")
            await writer.markPartial(checkedBy: [a: changed])
            check(reloads.count == before + 1, "and is left alone when nothing changes")
            """)
    }

    @Test func corruptOrNewerFileReadsAsNilAndTheNextWriteReplacesIt() throws {
        _ = try runWriter("""
            let a = UUID()
            try Data("not json".utf8).write(to: url)
            check(cache.load() == nil, "corrupt reads as nil")
            await writer.upsert(row: row(a))
            check(cache.load()?.schemaVersion == 1 && ids(cache.load()) == [a], "corrupt replaced by valid v1")
            let v2 = #"{"schemaVersion":2,"access":{"kind":"lifetime"},"rows":[]}"#
            try Data(v2.utf8).write(to: url)
            check(cache.load() == nil, "v2 reads as nil")
            await writer.retainOnly(serverIDs: [])
            let snap = cache.load()
            check(snap?.schemaVersion == 1 && snap?.access == .unknown && snap?.rows.isEmpty == true,
                  "v2 replaced by an empty v1 snapshot")
            // Two different rows of one server: neither may be picked. Each alone is valid.
            let clearRow = #"{"serverID":""# + a.uuidString + #"","checkedAt":1,"status":"clear","partial":false}"#
            let criticalRow = #"{"serverID":""# + a.uuidString + #"","checkedAt":2,"status":"critical","partial":true}"#
            func file(_ rows: String...) -> Data {
                Data((#"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":["# + rows.joined(separator: ",") + "]}").utf8)
            }
            for single in [clearRow, criticalRow] {
                try file(single).write(to: url)
                check(ids(cache.load()) == [a], "one row reads back")
            }
            try file(clearRow, criticalRow).write(to: url)
            check(cache.load() == nil, "conflicting rows of one server read as nil")
            """)
    }

    /// D107 medium: an empty-result row update still replaces a file that is present but unreadable or unsupported,
    /// so the widget reloads and stops showing unavailable.
    @Test func emptyResultStillReplacesAPresentButUnusableFile() throws {
        _ = try runWriter("""
            let a = UUID()
            let v2 = #"{"schemaVersion":2,"access":{"kind":"lifetime"},"rows":[]}"#
            let unusable = ["not json", v2]
            for (n, content) in unusable.enumerated() {
                for step in 0..<2 {
                    try Data(content.utf8).write(to: url)
                    let before = reloads.count
                    if step == 0 {
                        await writer.removeRows(serverIDs: [a])
                    } else {
                        await writer.retainOnly(serverIDs: [a])
                    }
                    let snap = cache.load()
                    check(snap?.schemaVersion == 1 && snap?.rows.isEmpty == true && snap?.access == .unknown,
                          "case \\(n) step \\(step): replaced by the empty v1 snapshot")
                    check(reloads.count == before + 1, "case \\(n) step \\(step): reloads once")
                }
            }
            // Once the file is valid, the same empty-result change is a no-op again.
            let settled = reloads.count
            await writer.removeRows(serverIDs: [a])
            check(reloads.count == settled, "a valid empty file is not rewritten")
            """)
    }

    @Test func noOpChangesNeitherWriteNorReload() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID()
            await writer.upsert(row: row(a, .warning))
            // Re-lay the same content with different bytes; a real write would normalise them.
            let marker = try Data(contentsOf: url) + Data("\\n".utf8)
            try marker.write(to: url)
            let before = reloads.count
            await writer.upsert(row: row(a, .warning))
            await writer.removeRows(serverIDs: [b])
            await writer.retainOnly(serverIDs: [a, b])
            check(reloads.count == before, "no-op changes do not reload")
            check(try Data(contentsOf: url) == marker, "no-op changes do not rewrite the file")
            await writer.upsert(row: row(a, .critical))
            check(reloads.count == before + 1, "a real change still reloads")
            check(try Data(contentsOf: url) != marker, "a real change rewrites the file")
            """)
    }

    @Test func missingFileNoOpCreatesNothingAndAFailedWriteIsSwallowed() throws {
        _ = try runWriter("""
            await writer.removeRows(serverIDs: [UUID()])
            await writer.retainOnly(serverIDs: [])
            check(!FileManager.default.fileExists(atPath: url.path), "no-op on a missing file creates no file")
            check(reloads.count == 0, "no-op on a missing file does not reload")
            // The cache path sits below a regular file, so the write cannot succeed.
            let blocker = harnessDirectory.appendingPathComponent("blocker")
            try Data("x".utf8).write(to: blocker)
            let badCache = HealthWidgetCache(fileURL: blocker.appendingPathComponent("health-widget.json"))
            let badReloads = Reloads()
            let badWriter = HealthWidgetCacheWriter(cache: badCache, reload: { badReloads.bump() })
            await badWriter.upsert(row: row(UUID()))
            check(badCache.load() == nil, "failed write leaves nothing readable")
            check(badReloads.count == 0, "failed write does not reload")
            """)
    }

    /// The widget keeps showing the last good file, whose rows carry their own age. A date without an end cannot be
    /// stored, so the write fails while the folder still allows a deletion.
    @Test func aFailedWriteKeepsTheExistingFile() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID()
            await writer.upsert(row: row(a, .warning))
            let stored = try Data(contentsOf: url)
            await writer.upsert(row: row(b, .critical, at: .infinity))
            await writer.beginBatch()
            await writer.upsert(row: row(b, .critical, at: .infinity))
            await writer.endBatch()
            check((try? Data(contentsOf: url)) == stored, "the old file is unchanged")
            check(reloads.count == 1, "a failed write does not reload")
            await writer.upsert(row: row(b, .critical))
            check(ids(cache.load()) == [a, b] && reloads.count == 2, "the next write succeeds and reloads")
            """)
    }

    @Test func concurrentUpdatesAreSerialised() throws {
        _ = try runWriter("""
            let all = (0..<40).map { _ in UUID() }
            await withTaskGroup(of: Void.self) { group in
                for id in all { group.addTask { await writer.upsert(row: row(id)) } }
            }
            check(ids(cache.load()) == Set(all), "all concurrent upserts survive")
            check(reloads.count == 40, "one reload per changing write")
            """)
    }

    @Test func batchedWritesStayDurableAndReloadOnce() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID(), c = UUID()
            await writer.beginBatch()
            await writer.upsert(row: row(a))
            await writer.upsert(row: row(b))
            check(ids(cache.load()) == [a, b], "writes inside a batch are durable at once")
            check(reloads.count == 0, "no reload while the batch is open")
            await writer.beginBatch()
            await writer.upsert(row: row(c))
            check(ids(cache.load()) == [a, b, c], "a write inside a nested batch is durable at once")
            await writer.endBatch()
            check(reloads.count == 0, "ending the nested batch does not reload")
            await writer.endBatch()
            check(reloads.count == 1, "one reload for the whole batch")
            check(ids(cache.load()) == [a, b, c], "all rows of the batch are kept")
            await writer.endBatch()
            check(reloads.count == 1, "ending again with nothing pending does nothing")
            await writer.beginBatch()
            await writer.upsert(row: row(a))
            await writer.endBatch()
            check(reloads.count == 1, "an unchanged batch requests no reload")
            await writer.setExpectedServerCount(3)
            check(cache.load()?.expectedServerCount == 3 && reloads.count == 2, "expected count is stored and reloads once")
            await writer.setExpectedServerCount(3)
            check(reloads.count == 2, "an unchanged expected count does not reload")
            await writer.retainOnly(serverIDs: [a])
            check(cache.load()?.expectedServerCount == 1, "expected count never exceeds the opted-in set")
            """)
    }

    @Test func containerlessReaderReadsNil() throws {
        let program = """
            import Foundation
            print(HealthWidgetCache(fileURL: nil).load() == nil ? "nil" : "FAIL")
            print(HealthWidgetCache.fileName)
            print(HealthWidgetCache.appGroupIdentifier)
            """
        let output = try SourceHarness.run(sourceFiles: [Self.readerFile], program: program, linkNodexCore: true)
        #expect(output.contains("nil"), "\(output)")
        #expect(!output.contains("FAIL"), "\(output)")
        #expect(output.contains("health-widget.json"))
        #expect(output.contains("group.com.magrathean.nodexApp.health"))
    }

    @Test func readerCompilesAloneAndImportsOnlyFoundationAndNodexCore() throws {
        // Compiled with no writer, logger or app type in the build: it must stand on its own.
        let output = try SourceHarness.run(
            sourceFiles: [Self.readerFile], program: "import Foundation\nprint(HealthWidgetCache.fileName)\n",
            linkNodexCore: true)
        #expect(output.contains("health-widget.json"))

        let source = try SourceHarness.text(Self.readerFile)
        let code = source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let range = line.range(of: "//") else { return String(line) }
                return String(line[..<range.lowerBound])
            }
            .joined(separator: "\n")
        let imports = code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("import ") }
        #expect(Set(imports) == ["import Foundation", "import NodexCore"], "\(imports)")
    }
}
