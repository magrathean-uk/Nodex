import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #10: a SwiftData load failure is surfaced, no SSH connection starts while
/// the trust store is unavailable, and the versioned schema opens 6.1.0 stores.
struct PersistentStoreAvailabilityTests {
    private static let modelSources = [
        "Nodex/Models/Models.swift",
        "Nodex/Models/Stores/MetricsStore.swift",
        "Nodex/Core/Utils/Logging.swift",
    ]

    private static let trustStoreGuard =
        "guard await MainActor.run(body: { KnownHostsStore.shared.isAvailable }) else {"

    /// `performConnect` opens every SSH connection and is open to any extension of the client, so each function that
    /// calls it, in whatever file, must refuse first while the trust store is unavailable.
    @Test
    func everyConnectionRefusesWithoutTrustStore() throws {
        var callers = 0
        var bootstraps: [String] = []
        for url in try SourceScan.swiftFiles(roots: ["Nodex/"]) {
            let code = SourceScan.stripCommentsAndStrings(try String(contentsOf: url, encoding: .utf8))
            let found = Self.connectCallers(in: code)
            callers += found.count
            for caller in found {
                #expect(caller.isGuarded, "\(url.lastPathComponent): \(caller.name) connects without the trust store check")
            }
            let count = code.components(separatedBy: "ClientBootstrap(").count - 1
            bootstraps += Array(repeating: url.lastPathComponent, count: count)
        }
        #expect(callers > 0, "no caller of performConnect was found; the check would be vacuous")
        // Nothing else opens a connection for the SSH library.
        #expect(bootstraps == ["RealSSHExecutor.swift"])
        let connect = try ConnectionLifecycleRuntimeTests.declaration(
            "func performConnect(", in: "Nodex/Services/SSH/Client/RealSSHExecutor.swift")
        #expect(connect.contains("ClientBootstrap("))

        let dataContainer = try SourceHarness.text("Nodex/Models/Data/DataContainer.swift")
        #expect(!dataContainer.contains("isStoredInMemoryOnly: true"))
    }

    /// Every call of `performConnect` in `code` (without comments and strings): the function around it, and whether
    /// that function checks the trust store before the call.
    private static func connectCallers(in code: String) -> [(name: String, isGuarded: Bool)] {
        var callers: [(name: String, isGuarded: Bool)] = []
        var from = code.startIndex
        while let call = code.range(of: "performConnect(", range: from..<code.endIndex) {
            from = call.upperBound
            let before = code[..<call.lowerBound]
            if before.hasSuffix("func ") { continue }
            guard let start = before.range(of: "func ", options: .backwards) else {
                callers.append((name: "code outside a function", isGuarded: false))
                continue
            }
            let body = before[start.upperBound...]
            // A function that ended before the call is not the one around it: the call sits in a property, say.
            var depth = 0
            let hasEnded = body.contains { character in
                if character == "{" { depth += 1 }
                if character == "}" { depth -= 1 }
                return character == "}" && depth == 0
            }
            callers.append((name: String(body.prefix { $0 != "(" }), isGuarded: !hasEnded && body.contains(trustStoreGuard)))
        }
        return callers
    }

    @Test
    func aConnectionWithoutTheTrustStoreCheckIsFound() {
        let check = Self.trustStoreGuard + " throw Refused() }"
        let source = """
            func checked() async throws { \(check); try await performConnect(to: a) }
            func late() async throws { try await performConnect(to: a); \(check) }
            func unchecked() async throws { try await performConnect(to: a) }
            func other() async throws { \(check) }
            var channel: Channel { get async throws { try await performConnect(to: a) } }
            """
        #expect(Self.connectCallers(in: source).map(\.isGuarded) == [true, false, false, false])
    }

    /// Every load first puts back a store that waits beside `storeURL`, so the test names its own file: without it,
    /// the default store of whoever runs the test would be searched, and changed.
    @Test(.timeLimit(.minutes(5)))
    func storeLoadFailureIsReportedAndRetryRecovers() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Data/DataContainer.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Stores/HostKeyTrustStore.swift",
            ] + Self.modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            let files = FileManager.default
            let old = Data("old".utf8)

            /// A folder with a store that an interrupted replacement left waiting. Returns the waiting folder.
            func interruptedReplacement(in directory: URL) -> URL {
                let waiting = directory.appendingPathComponent("Nodex-unreadable-waiting", isDirectory: true)
                try! files.createDirectory(at: waiting, withIntermediateDirectories: true)
                try! old.write(to: waiting.appendingPathComponent("Nodex.store"))
                return waiting
            }

            Task { @MainActor in
                let root = harnessDirectory
                let directory = root.appendingPathComponent("fixture", isDirectory: true)
                let waiting = interruptedReplacement(in: directory)
                // Another store beside the fixture, in the same state. Nothing may touch it.
                let outside = root.appendingPathComponent("outside", isDirectory: true)
                let outsideWaiting = interruptedReplacement(in: outside)
                func outsideIsUntouched() -> Bool {
                    (try? files.contentsOfDirectory(atPath: outside.path)) == [outsideWaiting.lastPathComponent]
                        && (try? files.contentsOfDirectory(atPath: outsideWaiting.path)) == ["Nodex.store"]
                        && (try? Data(contentsOf: outsideWaiting.appendingPathComponent("Nodex.store"))) == old
                }
                let broken = directory.appendingPathComponent("Broken.store")
                try! Data(repeating: 0x5A, count: 8192).write(to: broken)
                let healthy = directory.appendingPathComponent("Nodex.store")

                var openThrew = false
                do { _ = try DataContainer.openPersistentStore(url: broken) } catch { openThrew = true }

                var useHealthy = false
                let controller = PersistentStoreController(open: {
                    try DataContainer.openPersistentStore(url: useHealthy ? healthy : broken)
                }, storeURL: healthy)
                let first = controller.load()
                let recovered = (try? Data(contentsOf: healthy)) == old && !files.fileExists(atPath: waiting.path)
                print("RECOVERY:\\(recovered),\\(outsideIsUntouched())")
                // Those bytes are no store, so the retry starts without them.
                try? files.removeItem(at: healthy)
                var firstState = "other"
                if case .unavailable(let message) = controller.state, !message.isEmpty { firstState = "unavailable" }

                let trust = KnownHostsStore()
                let trustBefore = trust.isAvailable

                useHealthy = true
                let second = controller.load()
                var secondState = "other"
                if case .ready = controller.state { secondState = "ready" }
                if let second { trust.configure(context: second.mainContext) }

                print("RESULT:\\(openThrew),\\(first == nil),\\(firstState),\\(trustBefore),\\(second != nil),\\(secondState),\\(trust.isAvailable)")
                print("OUTSIDE:\\(outsideIsUntouched())")
                exit(0)
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )

        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines.contains("RECOVERY:true,true"), "\(output)")
        #expect(lines.contains("RESULT:true,true,unavailable,false,true,ready,true"), "\(output)")
        #expect(lines.contains("OUTSIDE:true"), "\(output)")
    }

    /// A damaged file: only a failed Retry offers new data, the old files are kept unchanged in a folder, and
    /// they go back when a new store does not open either.
    @Test(.timeLimit(.minutes(5)))
    func anUnreadableStoreIsSetAsideOnlyOnRequestAndNeverLost() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Data/DataContainer.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Stores/HostKeyTrustStore.swift",
            ] + Self.modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            struct NoStore: Error {}
            let files = FileManager.default
            let damaged = Data(repeating: 0x5A, count: 8192)

            Task { @MainActor in
                let directory = harnessDirectory
                let store = directory.appendingPathComponent("Nodex.store")
                try! damaged.write(to: store)
                func folders() -> [URL] {
                    (try! files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
                        .filter { $0.lastPathComponent.contains("unreadable") }
                }

                var opens = false
                let controller = PersistentStoreController(open: {
                    guard opens else { throw NoStore() }
                    return try DataContainer.openPersistentStore(url: store)
                }, storeURL: store)
                _ = controller.load()
                let offeredAtOnce = controller.offersNewStore
                let early = controller.startNewStore() != nil
                _ = controller.load()
                print("OFFER:\\(offeredAtOnce),\\(early),\\(controller.offersNewStore)")

                // Nothing opens: twice in the same second, the old file is back in place and no folder is left.
                for _ in 0..<2 { _ = controller.startNewStore() }
                print("BACK:\\((try? Data(contentsOf: store)) == damaged),\\(folders().count)")

                // The app ends while the old files are set aside: before a new store exists, after it was created,
                // and with only a part moved. The next launch puts everything back before it opens anything.
                @MainActor func launch() -> String {
                    let next = PersistentStoreController(open: { throw NoStore() }, storeURL: store)
                    _ = next.load()
                    let wal = try? Data(contentsOf: URL(fileURLWithPath: store.path + "-wal"))
                    return "\\((try? Data(contentsOf: store)) == damaged)/\\(wal == Data("old".utf8))/\\(folders().count)"
                }
                let walFile = URL(fileURLWithPath: store.path + "-wal")
                try! Data("old".utf8).write(to: walFile)
                try! DataContainer.setStoreAside(store)
                let beforeNew = launch()
                try! DataContainer.setStoreAside(store)
                try! Data("new".utf8).write(to: store)
                try! Data("new".utf8).write(to: walFile)
                let afterNew = launch()
                let waiting = directory.appendingPathComponent("Nodex-unreadable-waiting", isDirectory: true)
                try! files.createDirectory(at: waiting, withIntermediateDirectories: false)
                try! files.moveItem(at: walFile, to: waiting.appendingPathComponent("Nodex.store-wal"))
                print("CRASH:\\(beforeNew),\\(afterNew),\\(launch())")

                opens = true
                let container = controller.startNewStore()
                let kept = folders().first.flatMap { try? Data(contentsOf: $0.appendingPathComponent("Nodex.store")) }
                let servers = container.flatMap { try? $0.mainContext.fetchCount(FetchDescriptor<ServerConfigRecord>()) }
                print("NEW:\\(container != nil),\\(kept == damaged),\\(folders().count),\\(servers ?? -1)")
                print("RESET:\\(DataContainer.deleteStoresSetAside(beside: store)),\\(folders().count),\\(files.fileExists(atPath: store.path))")
                exit(0)
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )

        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines.contains("OFFER:false,false,true"), "\(output)")
        #expect(lines.contains("BACK:true,0"), "\(output)")
        #expect(lines.contains("CRASH:true/true/0,true/true/0,true/true/0"), "\(output)")
        #expect(lines.contains("NEW:true,true,1,0"), "\(output)")
        #expect(lines.contains("RESET:true,0,true"), "\(output)")
    }

    /// 6.1.0 created its store with an unversioned schema and without the availability columns.
    @Test(.timeLimit(.minutes(5)))
    func unversionedStoreFrom610OpensThroughVersionedContainer() throws {
        // MetricsStore comes from the release too: its MetricRecord matches the MetricRecordData bridge of
        // that release (later releases made MetricRecord fields optional, #32).
        let result = try Self.upgrade(
            from: "v6.1.0",
            sources: [
                "Nodex/Models/Data/PersistentModels.swift", "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
            ],
            open: Self.unversionedContainer,
            metrics: Self.metricsBeforeAvailability
        )
        Self.expectShippedRows(result, metrics: Self.metricsBeforeAvailabilityRead)
    }

    /// The releases before 4.0 lack columns of the server row, so their stores match no version of the plan.
    @Test(.timeLimit(.minutes(5)))
    func storeFromBeforeTheSchemaVersionsOpens() throws {
        let result = try Self.upgrade(
            from: "release-2026-05-06",
            sources: ["Nodex/Models/Data/PersistentModels.swift", "Nodex/Models/Stores/MetricsStore.swift"],
            open: Self.unversionedContainer,
            metrics: Self.metricsBeforeAvailability
        )
        Self.expectShippedRows(result, metrics: Self.metricsBeforeAvailabilityRead)
    }

    /// How the releases before 2026.12.0 opened their store.
    private static let unversionedContainer = """
        let schema = Schema([
            ServerConfigRecord.self,
            MetricRecordData.self,
            KnownHostKeyRecord.self,
            KnownHostTrustEventRecord.self,
            SSHKeyRecord.self
        ])
        let config = ModelConfiguration("Nodex", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        """

    /// 2027.1.0 wrote the present columns under the version number of the older shape.
    @Test(.timeLimit(.minutes(5)))
    func storeFrom202710OpensAndKeepsItsMissingReadings() throws {
        let result = try Self.upgrade(
            from: "v2027.1.0",
            sources: [
                "Nodex/Models/Data/PersistentModels.swift", "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Stores/MetricsStore.swift", "Nodex/Models/Data/DataContainer.swift",
            ],
            open: "let container = try DataContainer.openPersistentStore(url: url)",
            // The first two rows hold the same zeroes and differ only in what was measured. The third has no flags:
            // that release had it from an older one.
            metrics: """
            MetricRecordData(
                serverId: db.id, timestamp: at(1), cpuUsage: 0, memoryUsage: 0, diskUsage: 3, cpuTemperature: 0,
                cpuMeasured: false, memoryMeasured: true, diskMeasured: true, networkMeasured: false),
            MetricRecordData(
                serverId: cache.id, timestamp: at(2), cpuUsage: 0, memoryUsage: 0, diskUsage: 0,
                cpuMeasured: true, memoryMeasured: false, diskMeasured: false, networkMeasured: true),
            MetricRecordData(serverId: db.id, timestamp: at(3), cpuUsage: 0, memoryUsage: 2, diskUsage: 0)
            """
        )
        Self.expectShippedRows(result, metrics: [
            "metric db.example nil/0.0/3.0/0.0/nil/nil",
            "metric cache.example 0.0/nil/nil/nil/0/0",
            "metric db.example 0.0/2.0/0.0/nil/0/0",
        ])
    }

    /// Rows of the releases without the availability columns. A zero there was stored as measured and stays a
    /// reading; only the temperature could be missing.
    private static let metricsBeforeAvailability = """
        MetricRecordData(
            serverId: db.id, timestamp: at(1), cpuUsage: 0, memoryUsage: 2, diskUsage: 3,
            networkRxBytes: 0, networkTxBytes: 7),
        MetricRecordData(
            serverId: cache.id, timestamp: at(2), cpuUsage: 1, memoryUsage: 0, diskUsage: 0, cpuTemperature: 0,
            networkRxBytes: 5, networkTxBytes: 0)
        """
    private static let metricsBeforeAvailabilityRead = [
        "metric db.example 0.0/2.0/3.0/nil/0/7",
        "metric cache.example 1.0/0.0/0.0/0.0/5/0",
    ]

    /// What `upgrade` stored besides the metrics, as its second program prints it.
    private static func expectShippedRows(
        _ result: (opened: [String], reopened: [String]), metrics: [String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let servers = ["server cache.example", "server db.example"]
        let trusted = ["trust db.example SHA256:shipped"]
        let others = [
            "audit mismatchDetected db.example SHA256:other",
            "audit trusted db.example SHA256:shipped",
            "key laptop kc-laptop SHA256:key ed25519",
        ]
        #expect(result.opened == servers + trusted + others + metrics, sourceLocation: sourceLocation)
        // The second program trusted one more host before it opened the store again.
        let added = ["trust web.example SHA256:new"]
        #expect(result.reopened == servers + trusted + added + others + metrics, sourceLocation: sourceLocation)
    }

    /// Sets `url` in the two programs of `upgrade` to the store that they share. It is in the test's folder, in which
    /// each of them has its own folder.
    private static let storeInTestFolder = """
        var folder = harnessDirectory
        while !folder.lastPathComponent.hasPrefix("nodex-schema-compat-"), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        let url = folder.appendingPathComponent("Nodex.store")
        """

    /// Creates a store with the sources of a release in one process, then opens it through the present
    /// container in another one. Returns what that one read, and what it read after it opened the store again.
    /// `metrics` is a list of rows for the servers `db` and `cache`.
    private static func upgrade(
        from tag: String, sources paths: [String], open: String, metrics: String
    ) throws -> (opened: [String], reopened: [String]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-schema-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let shippedSources = try paths.map { path in
            let target = directory.appendingPathComponent("shipped-" + URL(fileURLWithPath: path).lastPathComponent)
            try Data(try gitShow("\(tag):\(path)").utf8).write(to: target)
            return target.path
        }

        let created = try SourceHarness.run(
            sourceFiles: shippedSources + modelSources.filter { !$0.hasSuffix("MetricsStore.swift") },
            program: """
            import Darwin
            import Foundation
            import SwiftData

            // The releases still handed these two flags on; nothing reads them now.
            extension ServerCapabilities {
                var hasLsblkJSON: Bool { false }
                var hasIPJSON: Bool { false }
                init(
                    kernel: String? = nil, hasLsblk: Bool = false, hasLsblkJSON: Bool, hasIPJSON: Bool,
                    hasSystemctl: Bool = false, hasJournalctl: Bool = false, hasSudo: Bool = false,
                    passwordlessSudo: Bool = false, packageManager: PackageManager? = nil, hasSysstat: Bool = false,
                    hasSensors: Bool = false, hasNvme: Bool = false, hasEthtool: Bool = false,
                    hasDocker: Bool = false, dockerNeedsSudo: Bool = false, isPodman: Bool = false,
                    hasTmux: Bool = false, tmuxWorks: Bool = false
                ) {
                    self.init(
                        kernel: kernel, hasLsblk: hasLsblk, hasSystemctl: hasSystemctl, hasJournalctl: hasJournalctl,
                        hasSudo: hasSudo, passwordlessSudo: passwordlessSudo, packageManager: packageManager,
                        hasSysstat: hasSysstat, hasSensors: hasSensors, hasNvme: hasNvme, hasEthtool: hasEthtool,
                        hasDocker: hasDocker, dockerNeedsSudo: dockerNeedsSudo, isPodman: isPodman, hasTmux: hasTmux,
                        tmuxWorks: tmuxWorks
                    )
                }
            }

            func server(_ name: String) -> HostConfig {
                HostConfig(
                    id: UUID(),
                    displayName: name,
                    hostname: name + ".example",
                    port: 22,
                    username: "root",
                    pollIntervalSeconds: 5,
                    alertLookbackMinutes: 60
                )
            }
            func at(_ second: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + second) }

            Task { @MainActor in
                do {
                    \(storeInTestFolder)
                    \(open)
                    let context = container.mainContext
                    let db = server("db"), cache = server("cache")
                    for config in [db, cache] { context.insert(ServerConfigRecord(from: config)) }
                    let metrics = [
                        \(metrics)
                    ]
                    for metric in metrics { context.insert(metric) }
                    context.insert(KnownHostKeyRecord(host: "db.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:shipped", publicKey: "ssh-ed25519 AAAA"))
                    context.insert(KnownHostTrustEventRecord(host: "db.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:shipped", actionRaw: "trusted"))
                    context.insert(KnownHostTrustEventRecord(host: "db.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:other", actionRaw: "mismatchDetected"))
                    context.insert(SSHKeyRecord(name: "laptop", fingerprint: "SHA256:key", keychainID: "kc-laptop", keyType: "ed25519"))
                    try context.save()
                    print("created")
                    exit(0)
                } catch {
                    print("create failed: \\(error)")
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true, in: directory
        )
        #expect(created.split(whereSeparator: \.isNewline).last == "created")

        let opened = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Data/DataContainer.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
            ] + modelSources,
            program: """
            import Darwin
            import Foundation
            import SwiftData

            @MainActor func show(_ container: ModelContainer, as title: String) throws {
                let context = container.mainContext
                let servers = try context.fetch(FetchDescriptor<ServerConfigRecord>())
                let names = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.hostname) })
                func text<Value>(_ value: Value?) -> String { value.map { "\\($0)" } ?? "nil" }

                var lines = names.values.sorted().map { "server \\($0)" }
                lines += try context.fetch(FetchDescriptor<KnownHostKeyRecord>())
                    .map { "trust \\($0.host) \\($0.fingerprint)" }.sorted()
                lines += try context.fetch(FetchDescriptor<KnownHostTrustEventRecord>())
                    .map { "audit \\($0.actionRaw) \\($0.host) \\($0.fingerprint)" }.sorted()
                lines += try context.fetch(FetchDescriptor<SSHKeyRecord>())
                    .map { "key \\($0.name) \\($0.keychainID) \\($0.fingerprint) \\($0.keyType)" }.sorted()
                let metrics = try context.fetch(FetchDescriptor<MetricRecordData>()).map { $0.toMetricRecord() }
                lines += metrics.sorted { $0.timestamp < $1.timestamp }.map { row in
                    let values = [
                        text(row.cpuUsage), text(row.memoryUsage), text(row.diskUsage), text(row.cpuTemperature),
                        text(row.networkRxBytes), text(row.networkTxBytes),
                    ]
                    return "metric \\(names[row.serverId] ?? "no server") \\(values.joined(separator: "/"))"
                }
                for line in lines { print("\\(title):\\(line)") }
            }

            Task { @MainActor in
                do {
                    \(storeInTestFolder)
                    let container = try DataContainer.openPersistentStore(url: url)
                    try show(container, as: "OPENED")
                    let context = container.mainContext
                    context.insert(KnownHostKeyRecord(host: "web.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:new", publicKey: "ssh-ed25519 BBBB"))
                    try context.save()
                    // The upgraded store must open again as well, with the same rows.
                    try show(try DataContainer.openPersistentStore(url: url), as: "REOPENED")
                    exit(0)
                } catch {
                    print("open failed: \\(error)")
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true, in: directory
        )
        func lines(_ title: String) -> [String] {
            opened.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(title + ":") }
                .map { String($0.dropFirst(title.count + 1)) }
        }
        return (lines("OPENED"), lines("REOPENED"))
    }

    private static func gitShow(_ object: String) throws -> String {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", SourceHarness.repoRoot.path, "show", object]
        let stdout = Pipe()
        git.standardOutput = stdout
        git.standardError = Pipe()
        try git.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else {
            throw SourceHarnessError.runFailed("git show \(object) failed; the release tag is required")
        }
        return text
    }
}
