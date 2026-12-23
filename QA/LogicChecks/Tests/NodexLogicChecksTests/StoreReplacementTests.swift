import Foundation
import Testing

/// A store that never opens can be set aside on request. The old files are kept, and no step that goes wrong may
/// leave the app with an empty store that nobody asked for. Real container and controller code on real files.
struct StoreReplacementTests {
    private static func run(_ body: String) throws -> [String] {
        try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Data/DataContainer.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Models.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct Boom: Error {}
            let files = FileManager.default
            let directory = files.temporaryDirectory
                .appendingPathComponent("nodex-replace-\\(UUID().uuidString)", isDirectory: true)
            let store = directory.appendingPathComponent("Nodex.store")
            let damaged = Data(repeating: 0x5A, count: 8192)

            func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
            func setAside() -> [String] {
                ((try? files.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.contains("unreadable") }.sorted()
            }
            func kept(_ folder: String) -> Data? { bytes(directory.appendingPathComponent(folder + "/Nodex.store")) }

            Task { @MainActor in
                do {
                    try files.createDirectory(at: directory, withIntermediateDirectories: true)
                    try damaged.write(to: store)
            \(body)
                    try? files.removeItem(at: directory)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true
        ).split(whereSeparator: \.isNewline).map(String.init)
    }

    @Test(.timeLimit(.minutes(5)))
    func aDamagedStoreIsKeptAndANewOneOpensOnlyOnRequest() throws {
        let lines = try Self.run("""
                let controller = PersistentStoreController(
                    open: { try DataContainer.openPersistentStore(url: store) }, storeURL: store)
                let first = controller.load() == nil && !controller.offersNewStore
                print("launch=\\(first) early=\\(controller.startNewStore() == nil) moved=\\(setAside().count)")
                let second = controller.load() == nil && controller.offersNewStore
                print("retry=\\(second) moved=\\(setAside().count) untouched=\\(bytes(store) == damaged)")

                let container = controller.startNewStore()
                container?.mainContext.insert(
                    KnownHostKeyRecord(host: "web.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:new", publicKey: "ssh-ed25519 AAAA"))
                try container?.mainContext.save()
                print("opened=\\(container != nil) folders=\\(setAside().count) kept=\\(setAside().first.flatMap(kept) == damaged)")

                // The next launch opens the new store and leaves the old one where it is.
                let relaunched = PersistentStoreController(
                    open: { try DataContainer.openPersistentStore(url: store) }, storeURL: store)
                let rows = try relaunched.load()?.mainContext.fetchCount(FetchDescriptor<KnownHostKeyRecord>())
                print("rows=\\(rows ?? -1) folders=\\(setAside().count)")
        """)
        // CoreData writes the damaged-store refusal to stderr; SourceHarness appends that after stdout.
        // The sibling availability tests already look for their own result lines among that output.
        let results = lines.filter {
            $0.hasPrefix("launch=") || $0.hasPrefix("retry=") || $0.hasPrefix("opened=") || $0.hasPrefix("rows=")
        }
        #expect(results == [
            "launch=true early=true moved=0",
            "retry=true moved=0 untouched=true",
            "opened=true folders=1 kept=true",
            "rows=1 folders=1",
        ], "\(lines.joined(separator: "\n"))")
    }

    @Test(.timeLimit(.minutes(5)))
    func theWriteAheadLogMovesWithItsStore() throws {
        let lines = try Self.run("""
                try Data("wal".utf8).write(to: URL(fileURLWithPath: store.path + "-wal"))
                try DataContainer.setStoreAside(store)
                let folder = try DataContainer.keepStoreSetAside(store)
                let wal = bytes(folder.appendingPathComponent("Nodex.store-wal")) == Data("wal".utf8)
                print("wal=\\(wal) left=\\(files.fileExists(atPath: store.path + "-wal")) folders=\\(setAside().count)")
        """)
        #expect(lines == ["wal=true left=false folders=1"])
    }

    /// The new store does not open and the old files cannot go back either: Retry must not open an empty store.
    @Test(.timeLimit(.minutes(5)))
    func retryPutsTheOldStoreBackBeforeItOpensAnything() throws {
        let lines = try Self.run("""
                func setWritable(_ writable: Bool) {
                    try? files.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: directory.path)
                }
                var openedWithoutTheOldFile = 0
                let controller = PersistentStoreController(open: {
                    // While the replacement is tried, the folder turns read-only, so nothing can be moved back.
                    if bytes(store) != damaged {
                        openedWithoutTheOldFile += 1
                        setWritable(false)
                    }
                    throw Boom()
                }, storeURL: store)
                controller.load()
                controller.load()
                print("replaced=\\(controller.startNewStore() != nil) attempts=\\(openedWithoutTheOldFile)")
                controller.load()
                print("blocked attempts=\\(openedWithoutTheOldFile) kept=\\(setAside().first.flatMap(kept) == damaged)")
                setWritable(true)
                controller.load()
                print("retry attempts=\\(openedWithoutTheOldFile) back=\\(bytes(store) == damaged) folders=\\(setAside().count)")

                // The same after a launch that finds the store set aside and none in its place.
                try DataContainer.setStoreAside(store)
                let relaunched = PersistentStoreController(open: { throw Boom() }, storeURL: store)
                relaunched.load()
                print("relaunch back=\\(bytes(store) == damaged) folders=\\(setAside().count)")
        """)
        #expect(lines == [
            "replaced=false attempts=1",
            "blocked attempts=1 kept=true",
            "retry attempts=1 back=true folders=0",
            "relaunch back=true folders=0",
        ])
    }
}
