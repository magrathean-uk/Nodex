import Foundation
import Testing

/// Output a hostile or unusual server can print must neither end the app nor read as a normal value. The app's
/// own Parsers.swift, its value models and the two view-model functions that use the numbers are cut from the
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
        let members = try ["func persistMetricSnapshot(", "func overviewFromSnapshot("].map {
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
        func disk(_ value: String) -> String { "8 0 sda \(value) 0 \(value) 1 \(value) 0 \(value) 1 0 \(value) 1" }
        func devices(_ now: String, _ before: String) -> Int {
            Parsers.parseDiskstats(currentRaw: disk(now), previousRaw: disk(before), intervalSeconds: 1).count
        }
        print("disk after-negative=\(devices(top, bottom)) from-zero=\(devices(top, "0"))")
    }

    func sizes() {
        let values = ["nan", "inf", "-2", "2K", "9000000T"].map { Parsers.bytes(fromSizeString: $0) }
        print("sizes \(values.map { size in size.map { "\($0)" } ?? "nil" }.joined(separator: " "))")
    }

    func snapshot(uptime: TimeInterval, interfaces: [NetworkInterfaceSample] = []) -> SystemSnapshot {
        SystemSnapshot(
            cpu: CPUSummary(totalUsage: 1, perCore: [], load1: 0, load5: 0, load15: 0, uptimeSeconds: uptime),
            memory: Parsers.parseMemory(from: ""), mounts: [], disks: [], interfaces: interfaces)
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
    sizes()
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
            "disk after-negative=0 from-zero=1", "sizes nil nil nil 2048 9223372036854775807",
        ])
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
