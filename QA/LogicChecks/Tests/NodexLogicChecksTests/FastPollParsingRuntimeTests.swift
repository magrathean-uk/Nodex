import Foundation
import Testing

/// Runs the app's own MonitoringService.parseFastPoll with its Parsers and value types, cut from the source, on
/// synthetic answers: the core poll, the combined answer that onboarding reads, and answers with missing or broken
/// sections.
struct FastPollParsingRuntimeTests {
    private static let scenarios = #"""
        func netDev(_ rx: String, _ tx: String) -> String {
            "Inter-| Receive | Transmit\n face |bytes packets |bytes packets\n"
                + "  eth0: \(rx) 1 0 0 0 0 0 0 \(tx) 1 0 0 0 0 0 0"
        }
        func core(cpu: String, rx: String, tx: String) -> String {
            "[UPTIME]\n3600.00 7000.00\n\n[LOAD]\n0.50 0.25 0.10 1/99 1234\n\n"
                + "[MEMINFO]\nMemTotal: 1000 kB\nMemFree: 200 kB\nMemAvailable: 600 kB\n\n"
                + "[CPU_STAT]\n\(cpu)\n\n[NET_DEV]\n\(netDev(rx, tx))"
        }
        let slow = "\n\n[IP_ADDR]\n2: eth0    inet 192.0.2.7/24 brd 192.0.2.255 scope global eth0\n\n"
            + "[IP_ROUTE]\ndefault via 192.0.2.1 dev eth0\n\n[THERMAL]\ncpu-thermal:42000\n\n"
            + "[NET_SPEED]\n/sys/class/net/eth0/speed:1000\n\n[NET_STATE]\n/sys/class/net/eth0/operstate:up\n\n"
            + "[DF]\nFilesystem Type 1-blocks Used Available Capacity Mounted on\n/dev/sda1 ext4 1000 250 750 25% /\n"

        func show<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "none" }
        let service = MonitoringService()
        @MainActor func parse(_ label: String, _ raw: String, after cpu: CPUSummary? = nil, net: String? = nil) async
            -> CPUSummary
        {
            let result = await service.parseFastPoll(
                raw: raw, previousCPUSummary: cpu, previousNetDevRaw: net, interval: 2)
            let interfaces = result.0.interfaces.map {
                "\($0.name) ip=\(show($0.ipv4)) rate=\(show($0.rxBytesPerSec))/\(show($0.txBytesPerSec))"
                    + " total=\($0.rxTotalBytes)/\($0.txTotalBytes) speed=\(show($0.speed)) up=\($0.isUp)"
                    + " default=\($0.isDefaultRoute) link=\($0.linkState)"
            }
            print("\(label) cpu=\(show(result.1.totalUsage)) load=\(show(result.1.load1)) up=\(result.1.uptimeSeconds)"
                + " same=\(result.0.cpu == result.1) memory=\(result.0.memory.totalBytes)/\(result.0.memory.availableBytes)"
                + " mounts=\(result.0.mounts.map { "\($0.mountPoint) \($0.usedBytes)/\($0.totalBytes)" })"
                + " net=\(interfaces) temp=\(show(result.2))")
            // The last value is what the next poll compares its counters with: the network section, nothing else.
            let baseline = Mirror(reflecting: result).children.compactMap { $0.value as? String }
            print("\(label) texts=\(baseline.count) baseline=\(baseline.last == Parsers.splitSections(raw: raw)["NET_DEV"] ?? "")")
            return result.1
        }

        let first = core(cpu: "cpu 100 0 100 800 0 0 0 0", rx: "1000", tx: "500")
        let second = core(cpu: "cpu 150 0 150 900 0 0 0 0", rx: "3000", tx: "900")
        let cpu = await parse("core-first", first)
        _ = await parse("core-next", second, after: cpu, net: netDev("1000", "500"))
        _ = await parse("combined-first", first + slow)
        _ = await parse("combined-next", second + slow, after: cpu, net: netDev("1000", "500"))
        _ = await parse("missing", "[UPTIME]\n60.0 60.0\n\n[LOAD]\n0.1 0.1 0.1 1/9 9", after: cpu, net: netDev("1", "1"))
        _ = await parse("broken", core(cpu: "cpu x y", rx: "1", tx: "2") + "\n\n[DF]\nno table\n\n[THERMAL]\n:::")
        _ = await parse("empty", "")
        """#

    @Test(.timeLimit(.minutes(5)))
    func everyAnswerKeepsItsReadingsAndItsNetworkBaseline() throws {
        let parsers = try SourceHarness.text("Nodex/Services/SSH/Parsers/Parsers.swift")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("import ") }
            .joined(separator: "\n")
        // The value types only: the rest of the file needs the Keychain.
        let allModels = try SourceHarness.text("Nodex/Models/Models.swift")
        let start = try #require(allModels.range(of: "\nenum AuthMethod"))
        let end = try #require(allModels.range(of: "\n// MARK: - Action Types"))
        let parse = try ConnectionLifecycleRuntimeTests.declaration(
            "func parseFastPoll(", in: "Nodex/Models/Stores/Stores.swift")
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
                import Foundation
                import NodexCore
                struct Logger: Sendable {
                    static let ssh = Logger()
                    func debug(_ message: String) {}
                    func warning(_ message: String) {}
                }
                \(allModels[start.lowerBound..<end.lowerBound])
                \(parsers)
                actor MonitoringService {
                \(parse)
                }
                \(Self.scenarios)
                """,
            linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        let memory = "same=true memory=1024000/614400"
        func eth0(_ address: String, _ rate: String, _ total: String, _ link: String) -> String {
            "net=[\"eth0 ip=\(address) rate=\(rate) total=\(total) \(link)\"]"
        }
        let coreOnly = "speed=none up=false default=false link=notReported"
        let linkUp = "speed=1000 up=true default=true link=up"
        let root = "mounts=[\"/ 250/1000\"]"
        var expected = [
            "core-first cpu=none load=0.5 up=3600.0 \(memory) mounts=[] \(eth0("none", "none/none", "1000/500", coreOnly)) temp=none",
            "core-next cpu=50.0 load=0.5 up=3600.0 \(memory) mounts=[] \(eth0("none", "1000.0/200.0", "3000/900", coreOnly)) temp=none",
            "combined-first cpu=none load=0.5 up=3600.0 \(memory) \(root) \(eth0("192.0.2.7", "none/none", "1000/500", linkUp)) temp=42.0",
            "combined-next cpu=50.0 load=0.5 up=3600.0 \(memory) \(root) \(eth0("192.0.2.7", "1000.0/200.0", "3000/900", linkUp)) temp=42.0",
            "missing cpu=none load=0.1 up=60.0 same=true memory=0/0 mounts=[] net=[] temp=none",
            "broken cpu=none load=0.5 up=3600.0 \(memory) mounts=[] \(eth0("none", "none/none", "1/2", coreOnly)) temp=none",
            "empty cpu=none load=none up=0.0 same=true memory=0/0 mounts=[] net=[] temp=none",
        ]
        // The whole answer is not handed back beside its network section.
        for label in ["core-first", "core-next", "combined-first", "combined-next", "missing", "broken", "empty"] {
            expected.append("\(label) texts=1 baseline=true")
        }
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
