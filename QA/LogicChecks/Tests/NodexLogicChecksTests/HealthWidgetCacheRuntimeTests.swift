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
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodex-widget-cache-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("health-widget.json")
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
            try? FileManager.default.removeItem(at: dir)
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

    @Test func removeAndRetainOnlyDropRowsAndKeepAccess() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID(), c = UUID()
            await writer.setAccess(.lifetime, sequence: 1)
            for id in [a, b, c] { await writer.upsert(row: row(id)) }
            await writer.removeRows(serverIDs: [b, UUID()])
            check(ids(cache.load()) == [a, c], "removeRows removes only the named rows")
            await writer.retainOnly(serverIDs: [c, UUID()])
            check(ids(cache.load()) == [c], "retainOnly drops everything else")
            check(cache.load()?.access == .lifetime, "row changes keep access")
            await writer.retainOnly(serverIDs: [])
            check(cache.load()?.rows.isEmpty == true, "retainOnly empty clears rows")
            check(cache.load()?.access == .lifetime, "access survives an emptied cache")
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

    @Test func accessChangeKeepsRowsAndRowChangeKeepsAccess() throws {
        _ = try runWriter("""
            let a = UUID()
            let until = Date(timeIntervalSinceReferenceDate: 5_000)
            await writer.upsert(row: row(a, .info))
            await writer.setAccess(.until(until), sequence: 2)
            check(cache.load()?.access == .until(until), "access written")
            check(cache.load()?.rows == [row(a, .info)], "access change keeps rows")
            await writer.upsert(row: row(a, .critical))
            check(cache.load()?.access == .until(until), "row change keeps access")
            await writer.setAccess(.inactive, sequence: 3)
            check(cache.load()?.rows == [row(a, .critical)], "second access change keeps rows")
            """)
    }

    @Test func corruptOrNewerFileReadsAsNilAndTheNextWriteReplacesIt() throws {
        _ = try runWriter("""
            let a = UUID(), b = UUID()
            try Data("not json".utf8).write(to: url)
            check(cache.load() == nil, "corrupt reads as nil")
            await writer.upsert(row: row(a))
            check(cache.load()?.schemaVersion == 1 && ids(cache.load()) == [a], "corrupt replaced by valid v1")
            let v2 = #"{"schemaVersion":2,"access":{"kind":"lifetime"},"rows":[]}"#
            try Data(v2.utf8).write(to: url)
            check(cache.load() == nil, "v2 reads as nil")
            await writer.setAccess(.lifetime, sequence: 4)
            let snap = cache.load()
            check(snap?.schemaVersion == 1 && snap?.access == .lifetime && snap?.rows.isEmpty == true, "v2 replaced by empty v1 plus access")
            let dupeRow = #"{"serverID":""# + a.uuidString + #"","checkedAt":1,"status":"clear","partial":false}"#
            let dupes = #"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":["# + dupeRow + "," + dupeRow + "]}"
            try Data(dupes.utf8).write(to: url)
            check(cache.load() == nil, "duplicate rows read as nil")
            _ = b
            """)
    }

    /// D107 medium: a change whose result equals the empty default (removeRows, retainOnly,
    /// setAccess(.unknown)) still replaces a file that is present but unreadable or unsupported,
    /// so the widget reloads and stops showing unavailable.
    @Test func emptyResultStillReplacesAPresentButUnusableFile() throws {
        _ = try runWriter("""
            let a = UUID()
            let v2 = #"{"schemaVersion":2,"access":{"kind":"lifetime"},"rows":[]}"#
            let unusable = ["not json", v2]
            for (n, content) in unusable.enumerated() {
                for step in 0..<3 {
                    try Data(content.utf8).write(to: url)
                    let before = reloads.count
                    switch step {
                    case 0: await writer.removeRows(serverIDs: [a])
                    case 1: await writer.retainOnly(serverIDs: [a])
                    default: await writer.setAccess(.unknown, sequence: n)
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
            await writer.setAccess(.lifetime, sequence: 5)
            // Re-lay the same content with different bytes; a real write would normalise them.
            let marker = try Data(contentsOf: url) + Data("\\n".utf8)
            try marker.write(to: url)
            let before = reloads.count
            await writer.upsert(row: row(a, .warning))
            await writer.setAccess(.lifetime, sequence: 6)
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
            await writer.setAccess(.unknown, sequence: 7)
            check(!FileManager.default.fileExists(atPath: url.path), "no-op on a missing file creates no file")
            check(reloads.count == 0, "no-op on a missing file does not reload")
            // The cache path sits below a regular file, so the write cannot succeed.
            let blocker = dir.appendingPathComponent("blocker")
            try Data("x".utf8).write(to: blocker)
            let badCache = HealthWidgetCache(fileURL: blocker.appendingPathComponent("health-widget.json"))
            let badReloads = Reloads()
            let badWriter = HealthWidgetCacheWriter(cache: badCache, reload: { badReloads.bump() })
            await badWriter.upsert(row: row(UUID()))
            check(badCache.load() == nil, "failed write leaves nothing readable")
            check(badReloads.count == 0, "failed write does not reload")
            """)
    }

    @Test func aStaleAccessSequenceIsIgnored() throws {
        _ = try runWriter("""
            await writer.setAccess(.inactive, sequence: 2)
            await writer.setAccess(.lifetime, sequence: 1)
            check(cache.load()?.access == .inactive, "older lifetime must not resurrect access after a downgrade")
            await writer.setAccess(.lifetime, sequence: 3)
            check(cache.load()?.access == .lifetime, "a newer sequence applies")
            await writer.setAccess(.inactive, sequence: 3)
            check(cache.load()?.access == .inactive, "an equal sequence applies (same refresh)")
            """)
    }

    @Test func aFailedNonLifetimeWriteRemovesTheStaleFileAndLifetimeKeepsIt() throws {
        _ = try runWriter("""
            // A real failing write on an existing, readable file: once the process file-size
            // limit is below the snapshot size, the atomic write hits EFBIG, while reading and
            // removing the file still work. SIGXFSZ is ignored so the failure is an error, not a kill.
            signal(SIGXFSZ, SIG_IGN)
            var original = rlimit()
            getrlimit(RLIMIT_FSIZE, &original)
            func limitFileSize(_ bytes: UInt64?) {
                var limit = original
                if let bytes { limit.rlim_cur = rlim_t(bytes) }
                setrlimit(RLIMIT_FSIZE, &limit)
            }
            let until = Date(timeIntervalSinceReferenceDate: 5_000)
            await writer.setAccess(.until(until), sequence: 1)
            check(cache.load()?.access == .until(until), "access written before the limit")
            limitFileSize(8)
            let reloadsBefore = reloads.count
            await writer.setAccess(.lifetime, sequence: 2)
            check(cache.load()?.access == .until(until), "a failed lifetime write keeps the existing file")
            check(reloads.count == reloadsBefore, "a failed lifetime write does not reload")
            await writer.setAccess(.inactive, sequence: 3)
            check(!FileManager.default.fileExists(atPath: url.path), "a failed downgrade removes the stale file")
            check(cache.load() == nil, "the widget then reads unavailable")
            check(reloads.count == reloadsBefore + 1, "removal reloads once")
            limitFileSize(nil)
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

        let source = try String(contentsOf: SourceHarness.repoFile(Self.readerFile), encoding: .utf8)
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
