import Foundation
import Testing

/// #136: main-actor time and allocations of the real store on disk, for a week of history. It judges nothing, because
/// the numbers belong to the machine, so it only runs when asked:
///
///     NODEX_HISTORY_PROFILE=1 swift test --package-path QA/LogicChecks --filter HistoryStoreProfileTests
struct HistoryStoreProfileTests {
    static let steps = ["cold load", "range change", "expiry tick", "export", "save and thin", "save", "append", "retention"]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NODEX_HISTORY_PROFILE"] == "1"), .timeLimit(.minutes(15)))
    func measureEachStepOnTheMainActor() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: Self.program,
            linkNodexCore: true,
            optimized: true,
            limit: 600
        )
        print(output)
        let lines = output.split(whereSeparator: \.isNewline)
        for step in Self.steps {
            #expect(lines.contains { $0.hasPrefix(step + ":") }, "no result for \(step)")
        }
    }

    private static let program = """
    import Darwin
    import NodexCore
    import SwiftData

    // libmalloc calls this hook, which Instruments uses too, for each allocation. It is not public, so the result is
    // checked below and reported as unavailable when the hook does not count. Only the thread that measures counts;
    // `pthread_main_np` would not find it, because the main queue moves to another thread after `dispatchMain`.
    typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    let counts = UnsafeMutablePointer<Int>.allocate(capacity: 2)
    counts.initialize(repeating: 0, count: 2)
    let countedThread = UnsafeMutablePointer<pthread_t>.allocate(capacity: 1)
    countedThread.initialize(to: pthread_self())
    let hook = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?
        .assumingMemoryBound(to: Optional<MallocLogger>.self)
    let logger: MallocLogger = { type, _, second, third, _, _ in
        // Bit 2 is an allocation, bit 4 a release; both together are a reallocation, whose size comes third.
        guard type & 2 != 0, pthread_equal(pthread_self(), countedThread.pointee) != 0 else { return }
        counts[0] += 1
        counts[1] += Int(bitPattern: type & 4 != 0 ? third : second)
    }

    struct Cost { var milliseconds = 0.0, allocations = 0.0, kilobytes = 0.0 }

    /// `prepare` runs before each `work` and is neither timed nor counted.
    @MainActor func measure(
        _ times: Int, prepare: @MainActor (Int) -> Void = { _ in }, _ work: @MainActor (Int) -> Void
    ) -> Cost {
        // Timed without the hook, which slows allocations down; a second pass counts.
        var elapsed: UInt64 = 0
        for index in 0..<times {
            prepare(index)
            let start = DispatchTime.now().uptimeNanoseconds
            work(index)
            elapsed += DispatchTime.now().uptimeNanoseconds - start
        }
        counts[0] = 0
        counts[1] = 0
        countedThread.pointee = pthread_self()
        // A profiler that is attached has a hook of its own here, which it gets back.
        let attached = hook?.pointee
        for index in times..<(2 * times) {
            prepare(index)
            hook?.pointee = logger
            work(index)
            hook?.pointee = attached ?? nil
        }
        let each = Double(times)
        return Cost(milliseconds: Double(elapsed) / 1_000_000 / each,
                    allocations: Double(counts[0]) / each, kilobytes: Double(counts[1]) / 1024 / each)
    }

    Task { @MainActor in
        do {
            // Kept until after the count, because the compiler removes an allocation that is freed at once.
            var blocks: [UnsafeMutableRawPointer?] = []
            let probe = measure(10) { _ in blocks.append(malloc(1 << 20)) }
            for block in blocks { free(block) }
            let counted = probe.allocations >= 1 && probe.kilobytes >= 1024 && probe.kilobytes < 1100

            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodex-history-profile-\\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let container = try ModelContainer(
                for: Schema([MetricRecordData.self]),
                configurations: [ModelConfiguration(url: folder.appendingPathComponent("history.store"))])
            let store = MetricsStore.shared
            store.saveDelay = .seconds(3600)

            // Seven days, core samples each 30 seconds and slow ones each minute, some without a reading. Each run
            // has a server of its own with the same data, so an earlier run does not change a later one.
            let now = Date()
            let servers = [UUID(), UUID(), UUID()]
            let seed = ModelContext(container)
            for server in servers {
                var records: [MetricRecord] = []
                for index in 0..<(7 * 2880) {
                    let date = now.addingTimeInterval(Double(index - 7 * 2880) * 30)
                    records.append(MetricRecord(
                        serverId: server, timestamp: date, cpuUsage: index % 11 == 0 ? nil : Double(index * 37 % 100),
                        memoryUsage: 40, diskUsage: nil, networkRxBytes: 1, networkTxBytes: 2))
                    if index % 2 == 0 {
                        records.append(MetricRecord(
                            serverId: server, timestamp: date.addingTimeInterval(1), cpuUsage: nil, memoryUsage: nil,
                            diskUsage: 55, cpuTemperature: index % 14 == 0 ? nil : 50, networkRxBytes: nil, networkTxBytes: nil))
                    }
                }
                let kept = MetricsRetention.apply(records, now: now)
                if server == servers[0] { print("rows per server: \\(records.count) recorded, \\(kept.count) kept") }
                for record in kept { seed.insert(MetricRecordData(from: record)) }
            }
            try seed.save()

            var results: [String: [Cost]] = [:]
            for server in servers {
                @MainActor func note(_ step: String, _ cost: Cost) { results[step, default: []].append(cost) }
                @MainActor func read(hours: Double) {
                    let rows: [HistoryObservation]? = store.historyObservations(for: server, since: Date().addingTimeInterval(-hours * 3600))
                    precondition((rows ?? []).count > 1000, "the store has no history to measure")
                }

                // An empty range, so this is the fetch, the conversion and the first retention.
                note("cold load", measure(3) { _ in
                    store.setModelContext(ModelContext(container))
                    _ = store.records(for: server, since: .distantFuture)
                })
                // What the screen does on the main actor: to the week, on the minute in the day, and for a CSV of a week.
                note("range change", measure(50) { _ in read(hours: 168) })
                note("expiry tick", measure(50) { _ in read(hours: 24) })
                note("export", measure(50) { _ in read(hours: 168) })
                // The save that the app makes 5 seconds after a sample. The first one for a server, and then one each 5
                // minutes, also reads the rows older than a day and thins them. Loading and adding are not timed.
                @MainActor func addOne() { store.addRecord(serverId: server, cpu: 1, memory: 1, disk: nil) }
                note("save and thin", measure(3, prepare: { _ in
                    store.setModelContext(ModelContext(container))
                    addOne()
                }) { _ in store.flush() })
                note("save", measure(20, prepare: { _ in addOne() }) { _ in store.flush() })
                precondition(store.pendingRecordCount == 0, "a save failed")
                // The first sample runs retention; the ones after it are the ordinary ordered inserts.
                addOne()
                note("append", measure(100) { _ in addOne() })
                // Written now, so that they do not add to the saves of the next run.
                store.flush()
                // In memory only: an empty range at a clock that moves on by more than one thinning interval each time.
                let clock = Date()
                note("retention", measure(10) { index in
                    _ = store.records(for: server, since: .distantFuture, now: clock.addingTimeInterval(Double(index + 1) * 301))
                })
            }

            func list(_ costs: [Cost], _ value: (Cost) -> Double) -> String {
                let values = costs.map(value)
                return values.map { String(format: "%.3f", $0) }.joined(separator: ", ")
                    + String(format: " (median %.3f)", values.sorted()[values.count / 2])
            }
            for step in \(steps) {
                let costs = results[step] ?? []
                print("\\(step): ms each \\(list(costs, \\.milliseconds)); " + (counted
                    ? "allocations each \\(list(costs, \\.allocations)); KB each \\(list(costs, \\.kilobytes))"
                    : "allocations unavailable, use Instruments"))
            }
            try? FileManager.default.removeItem(at: folder)
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """
}
