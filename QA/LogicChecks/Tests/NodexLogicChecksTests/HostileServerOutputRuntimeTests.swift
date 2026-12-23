import Foundation
import Testing

/// Output a hostile or unusual server can print must neither end the app nor read as a normal value. The app's
/// own Parsers.swift, its value models and the view-model functions that use the numbers are cut from the
/// source and run on synthetic output; only the logger, the view model's state and the metrics store are stand-ins.
struct HostileServerOutputRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func text(_ path: String) throws -> String {
            try SourceHarness.text(path)
        }
        let parsers = try text("Nodex/Services/SSH/Parsers/Parsers.swift")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("import ") }
            .joined(separator: "\n")
        // The value types only: the rest of the file needs the Keychain.
        let allModels = try text("Nodex/Models/Models.swift")
        guard let start = allModels.range(of: "\nenum AuthMethod"),
            let end = allModels.range(of: "\n// MARK: - Action Types")
        else { throw SourceHarnessError.compileFailed("the value types moved in Models.swift") }
        let models = allModels[start.lowerBound..<end.lowerBound]
        let members = try ["func persistMetricSnapshot(", "static func makeEmptyOverview(", "func overviewFromSnapshot("].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/App/AppViewModel+Helpers.swift")
        }.joined(separator: "\n\n")
        let program = """
            import Foundation
            import NodexCore
            \(standIns)
            \(models)
            \(parsers)
            extension AppViewModel {
            \(members)
            }
            \(scenarios)
            """
        let result = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return result.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let standIns = #"""
    struct Logger: Sendable {
        static let ssh = Logger()
        func debug(_ message: String) {}
        func warning(_ message: String) {}
    }
    @MainActor final class FakeMetricsStore {
        var networkRx: Int64?
        func addRecord(
            serverId: UUID, cpu: Double?, memory: Double?, disk: Double?, temperature: Double?,
            networkRx: Int64?, networkTx: Int64?, diskObservedAt: Date?, temperatureObservedAt: Date?, timestamp: Date
        ) { self.networkRx = networkRx }
        func recordLatestReading(
            serverId: UUID, cpu: Double?, memory: Double?, disk: Double?, diskObservedAt: Date?, timestamp: Date
        ) {}
    }
    @MainActor final class AppViewModel {
        let isDemoMode = false
        var selectedServerID: UUID?
        var temperatures = SystemTemperatures()
        var lastMetricPersistedAt: Date?
        var lastMetricPersistenceSnapshot: MetricPersistenceSnapshot?
        let metricsStore = FakeMetricsStore()
    }
    """#

    static let scenarios = #"""
    let top = "9223372036854775807"
    let bottom = "-9223372036854775808"

    func meminfo() {
        let normal = Parsers.parseMemory(from: "MemTotal: 1000 kB\nMemAvailable: 400 kB\n")
        print("memory-normal used=\(normal.usedBytes)")
        let huge = Parsers.parseMemory(from: """
            MemTotal: 9007199254740992 kB
            MemAvailable: \(bottom) kB
            MemFree: \(top) kB
            Buffers: \(top) kB
            Cached: \(top) kB
            SReclaimable: \(top) kB
            SwapTotal: \(top) kB
            SwapFree: \(bottom) kB
            HugePages_Total: \(top)
            """)
        let breakdown = MemoryBreakdown(
            total: huge.totalBytes, available: huge.availableBytes, free: huge.freeBytes,
            buffers: huge.buffersBytes, cached: huge.cachedBytes)
        print("memory-huge total=\(huge.totalBytes > 0) cache=\((breakdown?.cacheAndBuffersBytes ?? 0) > 0)")
        let negative = Parsers.parseMemory(from: "MemTotal: -5 kB\nMemAvailable: 1 kB\n")
        print("memory-negative total=\(negative.totalBytes)")
    }

    func netDev(_ rx: String, _ name: String = "eth0") -> String { "\(name): \(rx) 1 0 0 0 0 0 0 \(rx) 1 0 0 0 0 0 0" }
    func interfaces(_ now: String, _ before: String?) -> [NetworkInterfaceSample] {
        Parsers.parseInterfaces(
            netDevRaw: now, ipAddrRaw: "", previousNetDevRaw: before, intervalSeconds: 1, defaultRouteIface: nil)
    }
    func counters() {
        print("net-after-negative rate=\(interfaces(netDev(top), netDev(bottom)).map(\.rxBytesPerSec))")
        print("net-negative count=\(interfaces(netDev(bottom), nil).count)")
    }

    func shown(_ value: Double?) -> String { value.map { "\($0)" } ?? "none" }

    // A reading the server did not give is no reading: never the average since boot, and never 0%.
    @MainActor func missingReadings() {
        func parse(_ stat: String, _ previous: CPUSummary?) -> CPUSummary {
            Parsers.parseCPU(from: stat, loadRaw: "0.42 0.30 0.20 1/90 1", uptimeRaw: "", previous: previous)
        }
        func show(_ label: String, _ cpu: CPUSummary) {
            print("cpu \(label)=\(shown(cpu.totalUsage)) waiting=\(cpu.isWaiting) cores=\(cpu.perCore.map(\.totalUsage))")
        }
        let first = parse("cpu 100 0 100 800 0 0 0 0 0 0\ncpu0 100 0 100 800 0 0 0 0 0 0", nil)
        let second = parse("cpu 130 0 130 840 0 0 0 0 0 0\ncpu0 130 0 130 840 0 0 0 0 0 0", first)
        show("first", first)
        show("second", second)
        show("restarted", parse("cpu 10 0 10 80 0 0 0 0 0 0\ncpu0 10 0 10 80 0 0 0 0 0 0", second))
        show("unreadable", parse("", second))
        show("not-numbers", parse("cpu nan inf 1 1 1 1 1 1", second))
        print("load read=\(shown(first.load1))")
        let none = Parsers.parseCPU(from: "", loadRaw: "", uptimeRaw: "", previous: nil)
        print("load missing=\(shown(none.load1)) \(shown(none.load5)) \(shown(none.load15))")
        let empty = AppViewModel.makeEmptyOverview()
        print("empty cpu=\(shown(empty.cpuUsagePercent)) waiting=\(empty.cpuIsWaiting) load=\(shown(empty.load1)) root=\(empty.rootVolume == nil ? "none" : "set")")
    }

    // One server, read by Overview's parsers and by the health check: reserved blocks, a virtual machine's
    // guest time and no MemAvailable must not make the two disagree.
    @MainActor func sameNumbers() {
        let before = "cpu 100 0 0 900 0 0 0 0 100 0"
        let after = "cpu 170 0 0 930 0 0 0 0 170 0"
        let memory = "MemTotal: 1000 kB\nMemFree: 100 kB\nBuffers: 100 kB\nCached: 200 kB\n"
        let sizes = "107374182400 83751862272 18253611008 83% /"
        let facts = BackgroundHostFactsPolicy.parse(
            "[CPU1]\n\(before)\n[CPU2]\n\(after)\n[MEM]\n\(memory)[DISK]\nFilesystem 1-blocks Used Available Capacity Mounted on\n/dev/sda1 \(sizes)\n").facts
        print("health cpu=\(shown(facts.cpuUsage)) memory=\(shown(facts.memoryUsage)) disk=\(shown(facts.diskUsage))")

        let first = Parsers.parseCPU(from: before, loadRaw: "", uptimeRaw: "", previous: nil)
        let overview = AppViewModel().overviewFromSnapshot(
            SystemSnapshot(
                cpu: Parsers.parseCPU(from: after, loadRaw: "", uptimeRaw: "", previous: first),
                memory: Parsers.parseMemory(from: memory),
                mounts: Parsers.parseMounts(dfRaw: "Filesystem Type 1-blocks Used Available Capacity Mounted on\n/dev/sda1 ext4 \(sizes)"),
                interfaces: []),
            cpuTemp: nil)
        let memoryUse = MetricReadingPolicy.percent(used: overview.memUsedBytes, total: overview.memTotalBytes)
        print("overview cpu=\(shown(overview.cpuUsagePercent)) memory=\(shown(memoryUse)) disk=\(shown(overview.rootVolume?.usagePercent))")
    }

    func mounts() {
        let found = Parsers.parseMounts(dfRaw: """
            Filesystem Type 1-blocks Used Available Capacity Mounted on
            overlay overlay 1000 400 600 40% /
            tmpfs tmpfs 1000 0 1000 0% /run
            overlay overlay 1000 400 600 40% /var/lib/docker/overlay2/a/merged
            /dev/sdb1 ext4 1000 100 900 - /data
            """)
        print("mounts \(found.map { "\($0.mountPoint):\(shown($0.usagePercent))" }.joined(separator: " "))")
    }

    func snapshot(uptime: TimeInterval, interfaces: [NetworkInterfaceSample] = []) -> SystemSnapshot {
        SystemSnapshot(
            cpu: CPUSummary(totalUsage: 1, perCore: [], load1: 0, load5: 0, load15: 0, uptimeSeconds: uptime),
            memory: Parsers.parseMemory(from: ""), mounts: [], interfaces: interfaces)
    }
    @MainActor func viewModel() {
        let model = AppViewModel()
        for text in ["inf", "nan", "1e30", "-5", "12345.6 99.0"] {
            let cpu = Parsers.parseCPU(from: "", loadRaw: "", uptimeRaw: text, previous: nil)
            let shown = model.overviewFromSnapshot(snapshot(uptime: cpu.uptimeSeconds), cpuTemp: nil).uptimeSeconds
            print("uptime \(text)=\(shown)")
        }
        for value in [Double.infinity, .nan, 1e30] {
            _ = model.overviewFromSnapshot(snapshot(uptime: value), cpuTemp: nil)
        }
        print("uptime-unchecked survived")

        let id = UUID()
        model.selectedServerID = id
        let two = interfaces(netDev("4700000000000000000") + "\n" + netDev("4700000000000000000", "eth1"), nil)
        model.persistMetricSnapshot(fullSnapshot: snapshot(uptime: 1, interfaces: two), cpuUsage: 1, serverID: id)
        print("network-total saturated=\(model.metricsStore.networkRx == Int64.max)")
    }

    func temperatures() {
        func polled(_ zones: String) -> String {
            Parsers.parseStaticPollSections(raw: "[THERMAL]\n\(zones)\n").thermalTemp.map { "\($0)" } ?? "none"
        }
        print("thermal acpitz-first=\(polled("acpitz:27800\nx86_pkg_temp:61000"))")
        print("thermal acpitz-only=\(polled("acpitz:27800"))")
        print("thermal unnamed=\(polled("27800"))")
        print("thermal arm=\(polled("gpu-thermal:50000\ncpu-thermal:52000"))")
        print("thermal soc=\(polled("soc-thermal:47000\ngpu-thermal:50000"))")
        print("thermal soc-then-cpu=\(polled("soc-thermal:47000\ncpu-thermal:52000"))")
        let sensors = #"{"coretemp-isa-0000":{"Package id 0":{"temp1_input":61.0}}}"#
        let fallback = Parsers.parseTemperatures(from: "[SENSORS]\n\(sensors)\n[THERMAL_ZONES]\nacpitz:30000\nx86_pkg_temp:\n")
        print("thermal unreadable-zone=\(fallback.cpu.map { "\($0.currentCelsius)" } ?? "none")")
    }

    // Plain `sensors` text: 400 digits fit in one line but not in a Double.
    func plainSensors() {
        let digits = String(repeating: "9", count: 400)
        let readings = SensorsOutputParser.parse(
            "coretemp-isa-0000\nPackage id 0: +\(digits).0°C  (high = +80.0°C)\n"
                + "Core 0: +49.0°C  (high = +\(digits).0°C, crit = +100.0°C)\n")
        print("sensors-text count=\(readings.count)")
        for reading in readings {
            let high = reading.highCelsius.map { "\($0)" } ?? "none"
            let critical = reading.criticalCelsius.map { "\($0)" } ?? "none"
            print("sensors-text \(reading.label)=\(reading.currentCelsius) high=\(high) crit=\(critical)")
        }
    }

    func journal(_ label: String, _ raw: String) {
        do {
            let events = try Parsers.parseJournalEvents(from: raw)
            let shown = events.map { "\($0.message.replacingOccurrences(of: "\n", with: "|"))/\($0.severity)/\($0.sourceService ?? "-")/\($0.program ?? "-")" }
            print("journal \(label)=\(shown.joined(separator: ","))")
        } catch {
            print("journal \(label) threw \(error.localizedDescription)")
        }
    }
    func journalGaps(_ label: String, _ raw: String) {
        do {
            let reading = try Parsers.parseJournal(from: raw)
            print("gaps \(label)=\(reading.events.count)/\(reading.unreadableEntries)/\(reading.hiddenFromAccount)")
        } catch {
            print("gaps \(label) threw")
        }
    }
    func journals() {
        let hint = "Hint: You are currently not seeing messages from other users and the system.\n"
            + "      Users in groups 'adm', 'systemd-journal' can see all messages.\n      Pass -q to turn off this notice.\n"
        journalGaps("one-unreadable", "{ broken\n" + #"{"MESSAGE":"ok"}"#)
        journalGaps("complete", #"{"MESSAGE":"ok"}"#)
        journalGaps("hint", hint + #"{"MESSAGE":"ok"}"#)
        journalGaps("hint-only", hint)
        journalGaps("no-files", "No journal files were found.\n-- No entries --\n")
        let coloured = #"{"MESSAGE":[27,91,51,49,109,102,97,105,108,101,100,27,91,48,109],"PRIORITY":"3","_SYSTEMD_UNIT":"web.service"}"#
        journal("plain", #"{"MESSAGE":"started","PRIORITY":"6","_SYSTEMD_UNIT":"web.service"}"#)
        journal("coloured", coloured)
        journal("session", #"{"MESSAGE":"refused","PRIORITY":"1","_SYSTEMD_UNIT":"session-12.scope","SYSLOG_IDENTIFIER":"sudo"}"#)
        journal("not-utf8", #"{"MESSAGE":[255,111,107]}"#)
        journal("repeated", #"{"MESSAGE":["one",[116,119,111]],"SYSLOG_IDENTIFIER":["app","other"]}"#)
        journal("null", #"{"MESSAGE":null}"#)
        journal("one-unreadable", "{ broken\n" + coloured)
        journal("all-unreadable", "{ broken\n{ broken")
        journal("not-a-journal", "permission denied")
        journal("empty", "\n")
        journal("no-entries", "Hint: You are currently not seeing messages from other users.\n-- No entries --\n")
    }

    meminfo()
    counters()
    missingReadings()
    sameNumbers()
    mounts()
    await viewModel()
    temperatures()
    plainSensors()
    journals()
    """#

    private func expectLines(_ expected: [String]) throws {
        let lines = try Self.output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func oversizedAndNegativeCountersDoNotEndTheApp() throws {
        try expectLines([
            "memory-normal used=614400", "memory-huge total=true cache=true", "memory-negative total=0",
            "net-after-negative rate=[0.0]", "net-negative count=0",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aMissingReadingIsNeitherZeroNorTheAverageSinceBoot() throws {
        try expectLines([
            "cpu first=none waiting=true cores=[]", "cpu second=60.0 waiting=false cores=[60.0]",
            "cpu restarted=none waiting=true cores=[]", "cpu unreadable=none waiting=false cores=[]",
            "cpu not-numbers=none waiting=false cores=[]", "load read=0.42", "load missing=none none none",
            "empty cpu=none waiting=true load=none root=none",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func overviewAndHealthRulesShowTheSameNumbers() throws {
        try expectLines([
            "health cpu=70.0 memory=60.0 disk=83.0", "overview cpu=70.0 memory=60.0 disk=83.0",
        ])
    }

    /// Without its root volume a container's disk reading would wait for ever.
    @Test(.timeLimit(.minutes(5)))
    func anOverlayRootIsAVolumeAndAContainerLayerIsNot() throws {
        try expectLines(["mounts /:40.0 /data:none"])
    }

    @Test(.timeLimit(.minutes(5)))
    func uptimeAndNetworkTotalsDoNotEndTheApp() throws {
        try expectLines([
            "uptime inf=0", "uptime nan=0", "uptime 1e30=0", "uptime -5=0", "uptime 12345.6 99.0=12345",
            "uptime-unchecked survived", "network-total saturated=true",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func onlyACPUZoneIsTheCPUTemperature() throws {
        try expectLines([
            "thermal acpitz-first=61.0", "thermal acpitz-only=none", "thermal unnamed=none", "thermal arm=52.0",
            "thermal soc=47.0", "thermal soc-then-cpu=52.0", "thermal unreadable-zone=61.0",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func anOverflowingPlainTextSensorValueIsNotATemperature() throws {
        try expectLines(["sensors-text count=1", "sensors-text Core 0=49.0 high=none crit=100.0"])
    }

    @Test(.timeLimit(.minutes(5)))
    func everyJournalFieldFormIsReadAndAnUnreadableJournalIsAnError() throws {
        try expectLines([
            "journal plain=started/info/web.service/-",
            "journal coloured=failed/warning/web.service/-",
            "journal session=refused/critical/session-12.scope/sudo",
            "journal not-utf8=\u{FFFD}ok/info/-/-",
            "journal repeated=one|two/info/app/app",
            "journal null=(no message)/info/-/-",
            "journal one-unreadable=failed/warning/web.service/-",
            "journal all-unreadable threw The server's journal could not be read.",
            "journal not-a-journal threw The server's journal could not be read.",
            "journal empty=", "journal no-entries=",
            // What a read left out is reported, so an empty list does not pass for a healthy server.
            "gaps one-unreadable=1/1/false", "gaps complete=1/0/false", "gaps hint=1/0/true", "gaps hint-only=0/0/true",
            "gaps no-files threw",
        ])
    }

    /// The polls' thermal line, taken from the source and run over a made-up sysfs tree: it names each zone and
    /// leaves out one whose temperature cannot be read.
    @Test
    func thermalLineNamesZonesAndSkipsUnreadableOnes() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")
        #expect(!source.contains(#"|| echo "0""#), "an unreadable zone must not become 0 degrees")
        let scripts = source.components(separatedBy: .newlines).filter { $0.contains("[THERMAL]") }.compactMap { line in
            line.range(of: "sh -c '").flatMap { start in
                line.range(of: "' 2>/dev/null", range: start.upperBound..<line.endIndex)
                    .map { String(line[start.upperBound..<$0.lowerBound]) }
            }
        }
        #expect(scripts.count == 2)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-thermal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (zone, type, temp) in [
            ("thermal_zone0", "acpitz", "27800"), ("thermal_zone1", "iwlwifi_1", nil), ("thermal_zone2", "x86_pkg_temp", "61000"),
        ] as [(String, String, String?)] {
            let directory = root.appendingPathComponent(zone, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "\(type)\n".write(to: directory.appendingPathComponent("type"), atomically: true, encoding: .utf8)
            if let temp {
                try "\(temp)\n".write(to: directory.appendingPathComponent("temp"), atomically: true, encoding: .utf8)
            }
        }
        for script in scripts {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script.replacingOccurrences(of: "/sys/class/thermal", with: root.path)]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()
            let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(printed == "acpitz:27800\nx86_pkg_temp:61000\n")
        }
    }
}
