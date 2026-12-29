import Foundation
import Testing

/// Issues #48, #54, #182 and #223: the app's own interface parser, the rate and metadata merges, the list's
/// speed text, and the stream monitor's frame rule are cut from the app source by name and run on synthetic output.
struct NetworkReadinessRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let parsers = "Nodex/Services/SSH/Parsers/Parsers.swift"
        let members = try [
            "static func parseNetworkSpeeds(", "static func parseInterfaces(", "static func parseNetDevCounters(",
            "static func parseIpAddrMap(",
        ].map { try decl($0, in: parsers) }
        let polling = "Nodex/App/PollingService.swift"
        let pollMembers = try ["nonisolated static func rateAwareNetwork(", "nonisolated static func keepingRates("]
            .map { try decl($0, in: polling) }
        let sample = try decl("struct NetworkInterfaceSample: Identifiable, Equatable, Sendable {", in: "Nodex/Models/Models.swift")
        let rowType = try decl("var interfaceType: String {", in: "Nodex/UI/Screens/Network/NetworkView.swift")
        let program = """
            import Foundation
            import NodexCore
            \(sample)
            enum Parsers {
            \(members.joined(separator: "\n\n"))
            }
            enum PollingService {
            \(pollMembers.joined(separator: "\n\n"))
            }
            struct Row {
                let interface: NetworkInterfaceSample
                \(rowType)
            }
            \(scenarios)
            """
        let result = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return result.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let scenarios = #"""
    let netDev = """
    Inter-|   Receive                                                |  Transmit
     face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        lo: 1000 10 0 0 0 0 0 0 1000 10 0 0 0 0 0 0
      eth0: 5000 50 0 0 0 0 0 0 7000 70 0 0 0 0 0 0
      eth1: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    """
    let states = """
    /sys/class/net/eth0/operstate:up
    /sys/class/net/eth1/operstate:down
    /sys/class/net/lo/operstate:unknown
    """
    func label(_ list: [NetworkInterfaceSample], _ name: String) -> String {
        list.first(where: { $0.name == name })?.linkState.label ?? "none"
    }
    let withState = Parsers.parseInterfaces(
        netDevRaw: netDev, ipAddrRaw: "", netSpeedRaw: nil, netStateRaw: states,
        previousNetDevRaw: nil, intervalSeconds: 1, defaultRouteIface: nil)
    print("withState eth0=\(label(withState, "eth0")) eth1=\(label(withState, "eth1")) lo=\(label(withState, "lo"))")
    print("withState eth1.isUp=\(withState.first(where: { $0.name == "eth1" })?.isUp ?? true)")
    let noState = Parsers.parseInterfaces(
        netDevRaw: netDev, ipAddrRaw: "", netSpeedRaw: nil, previousNetDevRaw: nil, intervalSeconds: 1,
        defaultRouteIface: nil)
    print("noState eth0=\(label(noState, "eth0")) isUp=\(noState.first(where: { $0.name == "eth0" })?.isUp ?? true)")

    // A fast poll (no link state) keeps what the static poll reported.
    let kept = PollingService.rateAwareNetwork(from: noState, previous: withState)
    print("fastPoll eth0=\(label(kept, "eth0")) eth1=\(label(kept, "eth1"))")

    // Issue #223: one row read twice, a second apart, by the poll and by the stream's meter.
    let headers = netDev.split(separator: "\n").prefix(2).joined(separator: "\n")
    func compare(_ label: String, _ first: String, _ second: String) {
        func poll(_ now: String, _ before: String?) -> NetworkInterfaceSample? {
            let list = Parsers.parseInterfaces(
                netDevRaw: "\(headers)\n\(now)\n", ipAddrRaw: "", previousNetDevRaw: before.map { "\(headers)\n\($0)\n" },
                intervalSeconds: 1, defaultRouteIface: nil)
            return list.first
        }
        func text(_ sample: NetworkInterfaceSample?) -> String {
            guard let sample else { return "no row" }
            func rate(_ value: Double?) -> String { value.map { "\(Int64($0))" } ?? "none" }
            return "\(sample.name) \(sample.rxTotalBytes)/\(sample.txTotalBytes) "
                + "rate \(rate(sample.rxBytesPerSec))/\(rate(sample.txBytesPerSec))"
        }
        var meter = NetworkStreamRateMeter()
        let baseline = meter.rates(from: "100.00 1.00\n\(headers)\n\(first)\n", receivedAt: Date())
        let next = meter.rates(from: "101.00 1.00\n\(headers)\n\(second)\n", receivedAt: Date())
        let rates = next.map { $0.map { "\($0.key) \($0.value.rx)/\($0.value.tx)" }.first ?? "baseline" } ?? "no row"
        print("\(label) poll: \(text(poll(first, nil))), then \(text(poll(second, first)))")
        print("\(label) stream: \(baseline == nil ? "no row" : "baseline"), then \(rates)")
    }
    func row(_ name: String, _ rx: String, _ tx: String) -> String { "\(name): \(rx) 10 0 0 0 0 0 0 \(tx) 20 0 0 0 0 0 0" }
    for name in ["eth0", "face0", "Internet0"] {
        compare(name, row(name, "1000", "2000"), row(name, "1500", "2700"))
    }
    compare("zero", row("eth0", "0", "0"), row("eth0", "0", "0"))
    compare("other columns", "eth0: 1000 n/a - 0 0 0 0 x 2000 n/a 0 0 0 0 0 x", "eth0: 1500 n/a - 0 0 0 0 x 2700 n/a 0 0 0 0 0 x")
    let good = row("eth0", "1500", "2700")
    compare("rx unreadable", row("eth0", "n/a", "2000"), good)
    compare("tx unreadable", row("eth0", "1000", "n/a"), good)
    compare("rx missing", row("eth0", "", "2000"), good)
    compare("tx missing", row("eth0", "1000", ""), good)
    compare("rx lost", good, row("eth0", "n/a", "2700"))
    compare("headers only", "", "")

    // A core poll during streaming keeps the stream's newer rates and takes the poll's metadata.
    func sample(_ rx: Double, speed: String?) -> NetworkInterfaceSample {
        NetworkInterfaceSample(
            id: "eth0", name: "eth0", ipv4: nil, ipv6: nil, rxBytesPerSec: rx, txBytesPerSec: rx,
            rxTotalBytes: Int64(rx), txTotalBytes: Int64(rx), isUp: true, isDefaultRoute: false, speed: speed)
    }
    let streamed = [sample(900, speed: nil)]
    let polled = [sample(100, speed: "1000")]
    let merged = PollingService.keepingRates(of: streamed, in: polled)
    print("merge rx=\(merged[0].rxBytesPerSec ?? -1) speed=\(merged[0].speed ?? "nil")")

    // Each speed as the kernel prints it, as the detail and the list show it. The last interface reports none.
    let speeds = ["0", "-1", "fast", "100", "999", "1000", "2500", "5000", "10000", "12500"]
    let speedDev = "h1\nh2\n" + (0...speeds.count).map { "  if\($0): 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n" }.joined()
    func interfaces(speedRaw: String?) -> [NetworkInterfaceSample] {
        Parsers.parseInterfaces(
            netDevRaw: speedDev, ipAddrRaw: "", netSpeedRaw: speedRaw, previousNetDevRaw: nil, intervalSeconds: 1,
            defaultRouteIface: nil)
    }
    func show(_ step: String, _ list: [NetworkInterfaceSample]) {
        for (index, reported) in (speeds + ["none"]).enumerated() {
            guard let interface = list.first(where: { $0.name == "if\(index)" }) else { continue }
            print("\(step) \(reported): \(interface.displaySpeed) | \(Row(interface: interface).interfaceType)")
        }
    }
    let slowPoll = interfaces(
        speedRaw: speeds.enumerated().map { "/sys/class/net/if\($0.offset)/speed:\($0.element)" }.joined(separator: "\n"))
    show("slowPoll", slowPoll)
    // A fast poll reads no speeds; a core poll during streaming keeps only the rates of the stream.
    show("fastPoll", PollingService.rateAwareNetwork(from: interfaces(speedRaw: nil), previous: slowPoll))
    show("streaming", PollingService.keepingRates(of: interfaces(speedRaw: nil), in: slowPoll))
    """#

    @Test func linkStateComesFromReportedOperstate() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("withState eth0=Up eth1=Down lo=Unknown"))
        #expect(lines.contains("withState eth1.isUp=false"))
        // Presence alone is never "Up".
        #expect(lines.contains("noState eth0=Detected isUp=false"))
    }

    @Test func fastPollKeepsReportedLinkState() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("fastPoll eth0=Up eth1=Down"))
    }

    /// The name of an interface never hides it, and both readers agree on every row.
    @Test func pollAndStreamReadTheSameRows() throws {
        let lines = try Self.output.get()
        for name in ["eth0", "face0", "Internet0"] {
            #expect(lines.contains("\(name) poll: \(name) 1000/2000 rate none/none, then \(name) 1500/2700 rate 500/700"))
            #expect(lines.contains("\(name) stream: baseline, then \(name) 500/700"))
        }
        #expect(lines.contains("zero poll: eth0 0/0 rate none/none, then eth0 0/0 rate 0/0"))
        #expect(lines.contains("zero stream: baseline, then eth0 0/0"))
        #expect(lines.contains("other columns poll: eth0 1000/2000 rate none/none, then eth0 1500/2700 rate 500/700"))
        #expect(lines.contains("other columns stream: baseline, then eth0 500/700"))
        #expect(lines.contains("headers only poll: no row, then no row"))
        #expect(lines.contains("headers only stream: no row, then no row"))
    }

    /// A byte total that is missing or unreadable is no reading: not zero, and not the packet count beside it.
    @Test(arguments: ["rx unreadable", "tx unreadable", "rx missing", "tx missing"])
    func rowWithoutAByteTotalIsNoReading(label: String) throws {
        let lines = try Self.output.get()
        #expect(lines.contains("\(label) poll: no row, then eth0 1500/2700 rate none/none"))
        #expect(lines.contains("\(label) stream: no row, then baseline"))
    }

    @Test func byteTotalLostAfterAReadingIsNoReading() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("rx lost poll: eth0 1500/2700 rate none/none, then no row"))
        #expect(lines.contains("rx lost stream: baseline, then no row"))
    }

    @Test func corePollDuringStreamingKeepsNewerRatesAndTakesMetadata() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("merge rx=900.0 speed=1000"))
    }

    @Test(arguments: ["slowPoll", "fastPoll", "streaming"])
    func listAndDetailShowTheExactLinkSpeed(step: String) throws {
        let lines = try Self.output.get()
        let expected = [
            ("100", "100 Mbps"), ("999", "999 Mbps"), ("1000", "1 Gbps"), ("2500", "2.5 Gbps"), ("5000", "5 Gbps"),
            ("10000", "10 Gbps"), ("12500", "12.5 Gbps"),
        ]
        for (reported, shown) in expected {
            #expect(lines.contains("\(step) \(reported): \(shown) | Adapter • \(shown)"))
        }
        for reported in ["0", "-1", "fast", "none"] {
            #expect(lines.contains("\(step) \(reported): Unknown | Adapter"))
        }
        let detail = try ConnectionLifecycleRuntimeTests.declaration(
            "private func linkStatusSection(", in: "Nodex/UI/Screens/Network/NetworkView.swift")
        #expect(detail.contains(#"CardRow(title: "Max Speed", value: interface.displaySpeed)"#))
    }

    @Test func routineRefreshesReuseCataloguesOrderAndRows() throws {
        func text(_ path: String) throws -> String {
            try SourceHarness.text(path)
        }
        let fast = try ConnectionLifecycleRuntimeTests.declaration(
            "func applyFastPollResult(", in: "Nodex/App/AppViewModel+Polling.swift")
        #expect(!fast.contains("updateSystemSurfaceCatalog()"))
        let catalog = try ConnectionLifecycleRuntimeTests.declaration(
            "func updateSystemSurfaceCatalog() {", in: "Nodex/App/AppViewModel+Helpers.swift")
        #expect(catalog.contains("surfaceCatalogGate.shouldPublish("))
        #expect(try text("Nodex/App/AppViewModel.swift").contains("didSet { if selectedServerID != oldValue"))
        let network = try text("Nodex/UI/Screens/Network/NetworkView.swift")
        #expect(network.contains("InterfaceOrderPolicy.orderedNames") && !network.contains(".sorted {"))
        let services = try text("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(services.contains("ServiceListPolicy.derive("))
        #expect(!services.contains("viewModel.services.filter"))
    }

    @Test func streamOnlyCountsFramesWithAReadableInterface() throws {
        // The meter answers nil for a frame without an interface (NetworkStreamRateMeterTests).
        let body = try ConnectionLifecycleRuntimeTests.declaration(
            "private func monitorLoop(", in: "Nodex/Models/Stores/Stores.swift")
        #expect(body.contains(
            "guard let rates = meter.rates(from: frame, receivedAt: Date()) else { continue }"))
    }

    @Test func guidanceAndStreamStateAreWiredThroughTheViews() throws {
        func text(_ path: String) throws -> String {
            try SourceHarness.text(path)
        }
        let network = try text("Nodex/UI/Screens/Network/NetworkView.swift")
        #expect(network.contains("NetworkStreamPolicy.status("))
        #expect(network.contains("PublicIPPolicy.display("))
        #expect(network.contains("InterfaceDetailResolution.resolve("))
        // The list and an interface's detail both keep the live stream; leaving both ends it.
        // Each open one has a name of its own, because two windows can show the same screen.
        for screen in ["list", "interface"] {
            #expect(network.contains(#"@State private var streamOwner = "\#(screen)-\(UUID().uuidString)""#))
        }
        for call in ["Appeared", "Disappeared"] {
            #expect(network.components(separatedBy: "viewModel.networkStreamScreen\(call)(streamOwner)").count == 3)
            #expect(network.components(separatedBy: "networkStreamScreen\(call)(").count == 3)
        }
        let root = try text("Nodex/UI/Navigation/RootTabView.swift")
        #expect(root.contains("viewModel.endUnseenNetworkStreaming()"))
        #expect(!root.contains("viewModel.endNetworkStreaming()") && !root.contains("dockerTabActive"))
        let containers = try text("Nodex/UI/Screens/Docker/DockerView.swift")
        #expect(containers.contains(#"@State private var pollOwner = "docker-\(UUID().uuidString)""#))
        #expect(!containers.contains("stopDockerPolling()") && !containers.contains("startDockerPolling()"))
        let grid = try text("Nodex/UI/Screens/Dashboard/OverviewMetricsGrid.swift")
        #expect(grid.contains("viewModel.capabilityGuidance"))
        let banner = try text("Nodex/UI/Common/SudoSuggestionBanner.swift")
        #expect(banner.contains("limitedMeasurements"))
        for path in ["Nodex/UI/Screens/Services/ServicesView.swift", "Nodex/UI/Screens/Dashboard/OverviewView.swift"] {
            let view = try text(path)
            #expect(view.contains("openSelectedServerSettings()"), "\(path) must keep the selected server")
            #expect(view.contains("SudoSuggestionPolicy.shouldShow("), "\(path) must respect a declined suggestion")
        }
        // Network readings need no sudo, so that tab does not ask for it.
        #expect(!network.contains("SudoSuggestionBanner"))
        let refresh = try ConnectionLifecycleRuntimeTests.declaration("func refreshCapabilities() async {", in: "Nodex/App/AppViewModel+Polling.swift")
        // A failed check is not marked ready.
        #expect(!refresh.components(separatedBy: "} catch {").last!.contains("capabilitiesReady = true"))
    }
}
