import Foundation
import Testing

/// What feeds the fleet board and the demo charts: the view model's own functions, cut from the source and run
/// against the real metrics store. Only the state they touch is a stand-in.
struct HistorySourcesRuntimeTests {
    private static func run(_ members: [(String, String)], _ body: String) throws -> [String] {
        let code = try members.map { try ConnectionLifecycleRuntimeTests.declaration($0.1, in: $0.0) }
            .joined(separator: "\n\n")
            // The program calls them from outside the type.
            .replacingOccurrences(of: "private func", with: "func")
        return try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Models.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: """
            import Darwin
            import Foundation
            import NodexCore
            import SwiftData

            struct DemoServer { let id = UUID() }

            @MainActor final class AppViewModel {
                static let demoServerConfig = DemoServer()
                var isDemoMode = false
                var selectedServerID: UUID?
                var lastMetricPersistedAt: Date?
                var lastMetricPersistenceSnapshot: MetricPersistenceSnapshot?
                let metricsStore = MetricsStore.shared
            }

            extension AppViewModel {
            \(code)
            }

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    MetricsStore.shared.setModelContext(container.mainContext)
                    let model = AppViewModel()
            \(body)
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

    /// A server whose values hardly move stores one row a minute, but every poll shows that it still answers.
    @Test(.timeLimit(.minutes(5)))
    func aSteadyServerStaysFreshBetweenItsHistoryRows() throws {
        let lines = try Self.run([("Nodex/App/AppViewModel+Helpers.swift", "func persistMetricSnapshot(")], """
                let steady = SystemSnapshot(
                    cpu: CPUSummary(totalUsage: 5, perCore: [], load1: 0, load5: 0, load15: 0, uptimeSeconds: 1),
                    memory: MemoryInfo(totalBytes: 100, usedBytes: 40, freeBytes: 60, availableBytes: 60, cachedBytes: 0,
                                       buffersBytes: 0, swapTotalBytes: 0, swapUsedBytes: 0),
                    mounts: [], interfaces: [])
                for interval in [10.0, 2.0] {
                    let id = UUID()
                    model.selectedServerID = id
                    model.lastMetricPersistedAt = nil
                    model.lastMetricPersistenceSnapshot = nil
                    let start = Date().addingTimeInterval(-600)
                    var fresh = true
                    for offset in stride(from: 0.0, to: 60.0, by: interval) {
                        let polledAt = start.addingTimeInterval(offset)
                        model.persistMetricSnapshot(fullSnapshot: steady, cpuUsage: 5, now: polledAt, serverID: id)
                        // Just before the next poll, which is when the board has the oldest reading.
                        let state = FleetSummaryPolicy.coverageState(
                            MetricsStore.shared.latestReadings[id], now: polledAt.addingTimeInterval(interval),
                            pollInterval: interval)
                        if state != .fresh { fresh = false }
                    }
                    let rows = MetricsStore.shared.records(for: id, since: .distantPast).count
                    print("interval=\\(Int(interval)) fresh=\\(fresh) rows=\\(rows)")
                }

                model.isDemoMode = true
                let demo = UUID()
                model.selectedServerID = demo
                model.persistMetricSnapshot(fullSnapshot: steady, cpuUsage: 5, serverID: demo)
                let demoRows = MetricsStore.shared.records(for: demo, since: .distantPast).count
                print("demo rows=\\(demoRows) read=\\(MetricsStore.shared.latestReadings[demo] != nil)")
        """)
        #expect(lines == [
            "interval=10 fresh=true rows=1",
            "interval=2 fresh=true rows=1",
            "demo rows=0 read=true",
        ])
    }

    /// Samples further apart than ChartGapPolicy.maxGap would be drawn as loose dots. A second start of the demo
    /// finds the history there and leaves it as it is: nothing is added, replaced or announced as new.
    @Test(.timeLimit(.minutes(5)))
    func demoHistoryIsDrawnAsOneLinePerChart() throws {
        let lines = try Self.run([("Nodex/App/AppViewModel+Demo.swift", "private func seedDemoMetricHistoryIfNeeded(")], """
                let id = AppViewModel.demoServerConfig.id
                @MainActor func rows() -> [String] {
                    MetricsStore.shared.records(for: id, since: .distantPast)
                        .map { "\\($0.id) \\($0.timestamp.timeIntervalSinceReferenceDate)" }
                }
                model.seedDemoMetricHistoryIfNeeded()
                let first = rows(), revision = MetricsStore.shared.historyRevision(for: id)
                model.seedDemoMetricHistoryIfNeeded()
                print("seeded=\\(!first.isEmpty) unchanged=\\(rows() == first)",
                      "revision=\\(MetricsStore.shared.historyRevision(for: id) - revision)")
                let now = Date()
                for hours in [1, 24] {
                    let rows = MetricsStore.shared.historyObservations(for: id, since: now.addingTimeInterval(-Double(hours) * 3600)) ?? []
                    let dataset = HistoryDatasetBuilder.build(
                        rows, key: HistoryDatasetKey(serverID: id, hours: hours, revision: 0), now: now)
                    let segments = dataset.series.map { Set($0.plot.map(\\.segment)).count }
                    print("hours=\\(hours) samples=\\(rows.count >= hours * 11) segments=\\(segments)")
                }
        """)
        #expect(lines == [
            "seeded=true unchanged=true revision=0",
            "hours=1 samples=true segments=[1, 1, 1, 1]",
            "hours=24 samples=true segments=[1, 1, 1, 1]",
        ])
    }
}
