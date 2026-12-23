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

            Task { @MainActor in
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("nodex-store-\\(UUID().uuidString)", isDirectory: true)
                try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let broken = directory.appendingPathComponent("Broken.store")
                try! Data(repeating: 0x5A, count: 8192).write(to: broken)
                let healthy = directory.appendingPathComponent("Nodex.store")

                var openThrew = false
                do { _ = try DataContainer.openPersistentStore(url: broken) } catch { openThrew = true }

                var useHealthy = false
                let controller = PersistentStoreController(open: {
                    try DataContainer.openPersistentStore(url: useHealthy ? healthy : broken)
                })
                let first = controller.load()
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
                exit(0)
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )

        let result = output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("RESULT:") }
        #expect(result == "RESULT:true,true,unavailable,false,true,ready,true", "\(output)")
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
                let directory = files.temporaryDirectory
                    .appendingPathComponent("nodex-aside-\\(UUID().uuidString)", isDirectory: true)
                try! files.createDirectory(at: directory, withIntermediateDirectories: true)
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
            metric: "MetricRecordData(serverId: server.id, timestamp: Date(), cpuUsage: 1, memoryUsage: 2, diskUsage: 3)"
        )
        #expect(result == #"RESULT:["db.example"],["SHA256:shipped"],1,1.0/2.0/3.0/nil,1,saved=2"#)
    }

    /// The releases before 4.0 lack columns of the server row, so their stores match no version of the plan.
    @Test(.timeLimit(.minutes(5)))
    func storeFromBeforeTheSchemaVersionsOpens() throws {
        let result = try Self.upgrade(
            from: "release-2026-05-06",
            sources: ["Nodex/Models/Data/PersistentModels.swift", "Nodex/Models/Stores/MetricsStore.swift"],
            open: Self.unversionedContainer,
            metric: "MetricRecordData(serverId: server.id, timestamp: Date(), cpuUsage: 1, memoryUsage: 2, diskUsage: 3)"
        )
        #expect(result == #"RESULT:["db.example"],["SHA256:shipped"],1,1.0/2.0/3.0/nil,1,saved=2"#)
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
            metric: """
            MetricRecordData(serverId: server.id, timestamp: Date(), cpuUsage: 0, memoryUsage: 2, diskUsage: 3,
                             cpuTemperature: 41, cpuMeasured: false, memoryMeasured: true, diskMeasured: true)
            """
        )
        #expect(result == #"RESULT:["db.example"],["SHA256:shipped"],1,nil/2.0/3.0/41.0,1,saved=2"#)
    }

    /// Creates a store with the sources of a release in one process, then opens it through the present
    /// container in another one. Returns what that one read.
    private static func upgrade(
        from tag: String, sources paths: [String], open: String, metric: String
    ) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-schema-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Nodex.store")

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

            Task { @MainActor in
                do {
                    let url = URL(fileURLWithPath: "\(storeURL.path)")
                    \(open)
                    let context = container.mainContext
                    let server = HostConfig(
                        id: UUID(),
                        displayName: "db",
                        hostname: "db.example",
                        port: 22,
                        username: "root",
                        pollIntervalSeconds: 5,
                        alertLookbackMinutes: 60
                    )
                    context.insert(ServerConfigRecord(from: server))
                    context.insert(\(metric))
                    context.insert(KnownHostKeyRecord(host: "db.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:shipped", publicKey: "ssh-ed25519 AAAA"))
                    context.insert(KnownHostTrustEventRecord(host: "db.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:shipped", actionRaw: "trusted"))
                    context.insert(SSHKeyRecord(name: "laptop", fingerprint: "SHA256:key", keychainID: "kc", keyType: "ed25519"))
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
            linkNodexCore: true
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

            Task { @MainActor in
                do {
                    let url = URL(fileURLWithPath: "\(storeURL.path)")
                    let container = try DataContainer.openPersistentStore(url: url)
                    let context = container.mainContext
                    let servers = try context.fetch(FetchDescriptor<ServerConfigRecord>())
                    let trust = try context.fetch(FetchDescriptor<KnownHostKeyRecord>())
                    let events = try context.fetchCount(FetchDescriptor<KnownHostTrustEventRecord>())
                    let metrics = try context.fetch(FetchDescriptor<MetricRecordData>()).map { row -> String in
                        let record = row.toMetricRecord()
                        let values = [record.cpuUsage, record.memoryUsage, record.diskUsage, record.cpuTemperature]
                        return values.map { value in value.map { "\\($0)" } ?? "nil" }.joined(separator: "/")
                    }
                    let keys = try context.fetchCount(FetchDescriptor<SSHKeyRecord>())
                    context.insert(KnownHostKeyRecord(host: "web.example", port: 22, username: "root", keyType: "ssh-ed25519", fingerprint: "SHA256:new", publicKey: "ssh-ed25519 BBBB"))
                    try context.save()
                    // The upgraded store must open again as well.
                    let again = try DataContainer.openPersistentStore(url: url)
                    let saved = try again.mainContext.fetchCount(FetchDescriptor<KnownHostKeyRecord>())
                    print("RESULT:\\(servers.map(\\.hostname)),\\(trust.map(\\.fingerprint)),\\(events),\\(metrics.joined(separator: ";")),\\(keys),saved=\\(saved)")
                    exit(0)
                } catch {
                    print("open failed: \\(error)")
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )
        return opened.split(whereSeparator: \.isNewline).first { $0.hasPrefix("RESULT:") }.map(String.init) ?? opened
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
