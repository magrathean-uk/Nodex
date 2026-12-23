import Foundation
import Testing

/// Issues #48 and #54: the app's own interface parser, the rate/metadata merges and the stream monitor's
/// frame rule are cut from the app source by name and run on synthetic output.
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

    // A core poll during streaming keeps the stream's newer rates and takes the poll's metadata.
    func sample(_ rx: Double, speed: String?) -> NetworkInterfaceSample {
        NetworkInterfaceSample(
            id: "eth0", name: "eth0", ipv4: nil, ipv6: nil, rxBytesPerSec: rx, txBytesPerSec: rx,
            rxTotalBytes: Int64(rx), txTotalBytes: Int64(rx), isUp: true, isDefaultRoute: false, speed: speed,
            rxHistory: [rx])
    }
    let streamed = [sample(900, speed: nil)]
    let polled = [sample(100, speed: "1000")]
    let merged = PollingService.keepingRates(of: streamed, in: polled)
    // Rate-only polls keep no per-interface history: nothing reads it (issue #63).
    var rolling = withState
    for _ in 0..<5 { rolling = PollingService.rateAwareNetwork(from: noState, previous: rolling) }
    print("rateHistory rx=\(rolling.map { $0.rxHistory.count }.reduce(0, +)) tx=\(rolling.map { $0.txHistory.count }.reduce(0, +))")
    print("merge rx=\(merged[0].rxBytesPerSec) speed=\(merged[0].speed ?? "nil") history=\(merged[0].rxHistory)")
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

    @Test func corePollDuringStreamingKeepsNewerRatesAndTakesMetadata() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("merge rx=900.0 speed=1000 history=[900.0]"))
    }

    @Test func ratePollsDoNotAccumulateUnreadHistory() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("rateHistory rx=0 tx=0"))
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
        for screen in ["list", "interface"] {
            #expect(network.contains("viewModel.networkStreamScreenAppeared(\"\(screen)\")"))
            #expect(network.contains("viewModel.networkStreamScreenDisappeared(\"\(screen)\")"))
        }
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
        let polling = try text("Nodex/App/AppViewModel+Polling.swift")
        let refresh = try ConnectionLifecycleRuntimeTests.declaration("func refreshCapabilities() async {", in: "Nodex/App/AppViewModel+Polling.swift")
        #expect(!polling.isEmpty)
        // A failed check is not marked ready.
        #expect(!refresh.components(separatedBy: "} catch {").last!.contains("capabilitiesReady = true"))
    }
}
