import Foundation
import Testing

/// The network totals of a history row are added up only when the poll stores one. The view model's own function
/// and the app's value types are cut from the source; the store is a stand-in that keeps what it is given.
struct HistoryNetworkTotalsRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        let allModels = try SourceHarness.text("Nodex/Models/Models.swift")
        // The value types only: the rest of the file needs the Keychain.
        guard let start = allModels.range(of: "\nenum AuthMethod"),
            let end = allModels.range(of: "\n// MARK: - Action Types")
        else { throw SourceHarnessError.compileFailed("the value types moved in Models.swift") }
        let persist = try ConnectionLifecycleRuntimeTests.declaration(
            "func persistMetricSnapshot(", in: "Nodex/App/AppViewModel+Helpers.swift")
        return try SourceHarness.run(
            sourceFiles: [],
            program: """
            import NodexCore
            \(standIns)
            \(allModels[start.lowerBound..<end.lowerBound])
            extension AppViewModel {
            \(persist)
            }
            \(scenarios)
            """,
            linkNodexCore: true
        ).split(whereSeparator: \.isNewline).map(String.init)
    }

    static let standIns = #"""
    /// Found before the one in NodexCore, so it counts the additions of the function under test.
    @MainActor enum SaturatingArithmetic {
        static var additions = 0
        static func add(_ a: Int64, _ b: Int64) -> Int64 {
            additions += 1
            return NodexCore.SaturatingArithmetic.add(a, b)
        }
    }
    @MainActor final class FakeMetricsStore {
        var rows: [HistoryObservation] = []
        var latest: [Date] = []
        func addRecord(
            serverId: UUID, cpu: Double?, memory: Double?, disk: Double?, temperature: Double?,
            networkRx: Int64?, networkTx: Int64?, diskObservedAt: Date?, temperatureObservedAt: Date?, timestamp: Date
        ) {
            rows.append(HistoryObservation(
                timestamp: timestamp, cpu: cpu, memory: memory, disk: disk, temperature: temperature,
                networkRx: networkRx, networkTx: networkTx))
        }
        func recordLatestReading(
            serverId: UUID, cpu: Double?, memory: Double?, disk: Double?, diskObservedAt: Date?, timestamp: Date
        ) { latest.append(timestamp) }
    }
    @MainActor final class AppViewModel {
        let isDemoMode = false
        var selectedServerID: UUID?
        var lastMetricPersistedAt: Date?
        var lastMetricPersistenceSnapshot: MetricPersistenceSnapshot?
        let metricsStore = FakeMetricsStore()
    }
    """#

    static let scenarios = #"""
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    /// One interface for each pair of received and sent bytes.
    func snapshot(_ counters: [[Int64]]) -> SystemSnapshot {
        SystemSnapshot(
            cpu: CPUSummary(totalUsage: 5, perCore: [], load1: 0, load5: 0, load15: 0, uptimeSeconds: 1),
            memory: MemoryInfo(
                totalBytes: 100, usedBytes: 40, freeBytes: 60, availableBytes: 60, cachedBytes: 0, buffersBytes: 0,
                swapTotalBytes: 0, swapUsedBytes: 0),
            mounts: [],
            interfaces: counters.enumerated().map { index, counter in
                NetworkInterfaceSample(
                    id: "eth\(index)", name: "eth\(index)", ipv4: nil, ipv6: nil, rxBytesPerSec: nil,
                    txBytesPerSec: nil, rxTotalBytes: counter[0], txTotalBytes: counter[1], isUp: true,
                    isDefaultRoute: index == 0, speed: nil)
            })
    }
    @MainActor func poll(_ label: String, times: Int, _ counters: (Int64) -> [[Int64]]) {
        let model = AppViewModel()
        let id = UUID()
        model.selectedServerID = id
        SaturatingArithmetic.additions = 0
        for index in 0..<times {
            model.persistMetricSnapshot(
                fullSnapshot: snapshot(counters(Int64(index))), cpuUsage: 5,
                now: start.addingTimeInterval(Double(index) * 2), serverID: id)
        }
        let store = model.metricsStore
        print("\(label) latest=\(store.latest.count) rows=\(store.rows.count) additions=\(SaturatingArithmetic.additions)")
        for line in HistoryCSVFormatter.render(store.rows).split(separator: "\n").dropFirst() {
            print("\(label) csv=\(line)")
        }
    }
    MainActor.assumeIsolated {
        // Two seconds apart: the 31st poll is a minute after the first, and stores its own totals.
        poll("steady", times: 30) { _ in [[1, 10], [2, 20], [3, 30], [4, 40]] }
        poll("minute", times: 31) { index in [[index, 0], [100, index * 2]] }
        poll("missing", times: 1) { _ in [] }
        poll("idle", times: 1) { _ in [[0, 0]] }
        poll("saturated", times: 1) { _ in [[.max - 1, 7], [5, .max]] }
    }
    """#

    private static func lines(_ label: String) throws -> [String] {
        try output.get().filter { $0.hasPrefix(label + " ") }.map { String($0.dropFirst(label.count + 1)) }
    }

    /// Every poll still counts as a sign of life; the four interfaces are added up for the one stored row.
    @Test(.timeLimit(.minutes(5)))
    func steadyPollsAddTotalsOnlyForTheStoredRow() throws {
        #expect(try Self.lines("steady") == [
            "latest=30 rows=1 additions=8",
            "csv=2023-11-14T22:13:20Z,5.0,40.0,,,10,100",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aStoredRowHasTheTotalsOfItsOwnPoll() throws {
        #expect(try Self.lines("minute") == [
            "latest=31 rows=2 additions=8",
            "csv=2023-11-14T22:13:20Z,5.0,40.0,,,100,0",
            "csv=2023-11-14T22:14:20Z,5.0,40.0,,,130,60",
        ])
    }

    /// No interface is a gap, a counter at zero is a reading, and a sum beyond the range stops at the limit.
    @Test(.timeLimit(.minutes(5)))
    func missingAndSaturatedCountersReachTheRowUnchanged() throws {
        #expect(try Self.lines("missing") == ["latest=1 rows=1 additions=0", "csv=2023-11-14T22:13:20Z,5.0,40.0,,,,"])
        #expect(try Self.lines("idle") == ["latest=1 rows=1 additions=2", "csv=2023-11-14T22:13:20Z,5.0,40.0,,,0,0"])
        #expect(try Self.lines("saturated") == [
            "latest=1 rows=1 additions=4",
            "csv=2023-11-14T22:13:20Z,5.0,40.0,,,9223372036854775807,9223372036854775807",
        ])
    }
}
