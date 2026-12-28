import Foundation
import Testing

/// #136: what History shows and exports from the real store equals a plain model of it: every sample, sorted by date
/// and then thinned once (D66). The store reaches the same rows by ordered inserts, retention at its boundaries and
/// range reads, so a change to any of those must keep this test green.
struct HistoryStoreReferenceTests {
    @Test(.timeLimit(.minutes(5)))
    func theStoreMatchesThePlainModelThroughInsertsFailureReloadAndAgeing() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: Self.program,
            linkNodexCore: true
        )
        #expect(output.split(whereSeparator: \.isNewline).map(String.init) == [
            "cold load: same",
            "inserts: same, revisions +24 +12",
            "late old samples: same, dropped true, gap filled true",
            "ranges: hour true, none true",
            "failed save: same, queued 38, revision +0",
            "saved: queued 0, reloaded same",
            "aged: same, fewer true, revision +1",
            "read again: revision +0",
            "timestamp,cpu_usage,memory_usage,disk_usage,temperature,network_rx,network_tx",
            "0,10.0,20.0,,,1,2",
            "1,,,30.0,40.5,,",
            "1,11.0,21.0,,,3,4",
            "2,,,,,,",
            "3,0.0,0.0,0.0,0.0,0,0",
            "ends with a newline: true",
        ])
    }

    private static let program = """
    import Darwin
    import NodexCore
    import SwiftData

    struct Boom: Error {}

    Task { @MainActor in
        do {
            let container = try ModelContainer(
                for: Schema([MetricRecordData.self]),
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let store = MetricsStore.shared
            store.setModelContext(container.mainContext)

            // The start of a thinning window, at most 5 minutes ago, so the time of day does not change the outcome.
            let window = HistoryRetentionPolicy.thinningInterval
            let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / window) * window)
            let first = UUID(), second = UUID()
            var given: [UUID: [MetricRecord]] = [first: [], second: []]

            func core(_ server: UUID, age: TimeInterval, cpu: Double?) -> MetricRecord {
                MetricRecord(serverId: server, timestamp: now.addingTimeInterval(-age), cpuUsage: cpu, memoryUsage: 40,
                             diskUsage: nil, networkRxBytes: cpu == nil ? nil : 7, networkTxBytes: cpu == nil ? nil : 8)
            }
            func slow(_ server: UUID, age: TimeInterval, disk: Double) -> MetricRecord {
                MetricRecord(serverId: server, timestamp: now.addingTimeInterval(-age), cpuUsage: nil, memoryUsage: nil,
                             diskUsage: disk, cpuTemperature: 50, networkRxBytes: nil, networkTxBytes: nil)
            }
            func expected(_ server: UUID, at clock: Date = now) -> [MetricRecord] {
                let sorted = given[server]!.enumerated().sorted {
                    ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset)
                }.map(\\.element)
                return HistoryRetentionPolicy.retainedIndices(sorted.map(\\.observation), now: clock).map { sorted[$0] }
            }
            @MainActor func rows(_ server: UUID, since: Date = .distantPast) -> [MetricRecord] {
                store.records(for: server, since: since)
            }
            // The same rows in the same order, and the same bytes in an export.
            func same(_ shown: [MetricRecord], _ wanted: [MetricRecord]) -> Bool {
                shown.map(\\.id) == wanted.map(\\.id)
                    && HistoryCSVFormatter.render(shown.map(\\.observation))
                        == HistoryCSVFormatter.render(wanted.map(\\.observation))
            }
            @MainActor func bothSame() -> String {
                same(rows(first), expected(first)) && same(rows(second), expected(second)) ? "same" : "DIFFERENT"
            }

            // On disk: samples about to pass a week and a day, two days ago a spike and a gap of an hour, and the
            // last two hours. Each part starts and ends with a window, 10 minutes or more from a limit.
            let hour = 3600.0, day = 86_400.0
            for server in [first, second] {
                let step = server == first ? 30.0 : 90.0
                for part in [(7 * day - 600, 600.0), (2 * day, 900.0), (2 * day - hour - 900, 900.0), (day - 600, 600.0), (2 * hour, 2 * hour - 600)] {
                    for (index, offset) in stride(from: 0, to: part.1, by: step).enumerated() {
                        let spike = part.0 == 2 * day && index == 4
                        given[server]!.append(index % 5 == 3
                            ? slow(server, age: part.0 - offset, disk: 30 + Double(index % 3))
                            : core(server, age: part.0 - offset, cpu: index % 7 == 6 ? nil : spike ? 100 : 5))
                    }
                }
            }
            let seed = ModelContext(container)
            for record in given.values.joined() { seed.insert(MetricRecordData(from: record)) }
            try seed.save()
            store.setModelContext(container.mainContext)
            print("cold load: \\(bothSame())")

            // Two servers in turn: newest, equal to the newest, and late, one of them equal to a stored date.
            let revisions = (store.historyRevision(for: first), store.historyRevision(for: second))
            @MainActor func add(_ record: MetricRecord) {
                given[record.serverId]!.append(record)
                store.addRecord(record)
            }
            for index in 0..<12 {
                let age = 500 - Double(index) * 30
                add(core(first, age: age, cpu: Double(index)))
                add(index % 3 == 0 ? slow(first, age: age, disk: 60)
                    : core(first, age: index % 3 == 1 ? hour : 1000 + age, cpu: 90))
                add(core(second, age: index % 4 == 3 ? 1.5 * hour : age, cpu: Double(index)))
            }
            print("inserts: \\(bothSame()), revisions +\\(store.historyRevision(for: first) - revisions.0) +\\(store.historyRevision(for: second) - revisions.1)")

            // Late samples older than a day: one in a window that has a higher one, one in the hour without any.
            let low = core(first, age: 2 * day - 200, cpu: 1), alone = core(first, age: 2 * day - 1800, cpu: 1)
            add(low)
            add(alone)
            let ids = Set(rows(first).map(\\.id))
            print("late old samples: \\(bothSame()), dropped \\(!ids.contains(low.id)), gap filled \\(ids.contains(alone.id))")

            let since = now.addingTimeInterval(-hour)
            let inHour = same(rows(first, since: since), expected(first).filter { $0.timestamp >= since })
            print("ranges: hour \\(inHour), none \\(rows(first, since: .distantFuture).isEmpty)")

            let beforeFailure = store.historyRevision(for: first)
            store.flush(save: { _ in throw Boom() })
            print("failed save: \\(bothSame()), queued \\(store.pendingRecordCount), revision +\\(store.historyRevision(for: first) - beforeFailure)")

            // The disk does not keep the order of equal dates, so those rows are compared by identifier.
            store.flush()
            store.setModelContext(ModelContext(container))
            func byIdentifier(_ records: [MetricRecord]) -> [MetricRecord] {
                records.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
            }
            let reloaded = [first, second].allSatisfy { same(byIdentifier(rows($0)), byIdentifier(expected($0))) }
            print("saved: queued \\(store.pendingRecordCount), reloaded \\(reloaded ? "same" : "DIFFERENT")")

            // Half an hour later the samples near the limits have passed them.
            let later = now.addingTimeInterval(1800)
            let countBefore = rows(first).count
            let beforeAgeing = store.historyRevision(for: first)
            let aged = store.records(for: first, since: .distantPast, now: later)
            let agedSame = same(byIdentifier(aged), byIdentifier(expected(first, at: later)))
            print("aged: \\(agedSame ? "same" : "DIFFERENT"), fewer \\(aged.count < countBefore), revision +\\(store.historyRevision(for: first) - beforeAgeing)")
            _ = store.records(for: first, since: .distantPast, now: later)
            print("read again: revision +\\(store.historyRevision(for: first) - beforeAgeing - 1)")

            // The exact export, with each date shown as its place among the dates.
            let small = UUID()
            let start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) - 300)
            @MainActor func sample(_ second: Double, _ cpu: Double?, _ memory: Double?, _ disk: Double?, _ temperature: Double?, _ rx: Int64?, _ tx: Int64?) {
                store.addRecord(serverId: small, cpu: cpu, memory: memory, disk: disk, temperature: temperature,
                                networkRx: rx, networkTx: tx, timestamp: start.addingTimeInterval(second))
            }
            sample(0, 10, 20, nil, nil, 1, 2)
            sample(2, nil, nil, nil, nil, nil, nil)
            sample(1, nil, nil, 30, 40.5, nil, nil)
            sample(3, 0, 0, 0, 0, 0, 0)
            sample(1, 11, 21, nil, nil, 3, 4)
            let exported: [HistoryObservation]? = store.historyObservations(for: small, since: .distantPast)
            var csv = HistoryCSVFormatter.render(exported ?? [])
            let dates = ISO8601DateFormatter()
            for second in 0..<4 {
                csv = csv.replacingOccurrences(
                    of: dates.string(from: start.addingTimeInterval(Double(second))), with: "\\(second)")
            }
            print(csv, terminator: "")
            print("ends with a newline: \\(csv.hasSuffix("\\n"))")
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """
}
