import Foundation
import Testing

@testable import NodexCore

/// Issue #141: exports of one server and period share a file name, so an older one must not write over a newer one.
@MainActor
struct HistoryExporterTests {
    struct Failure: Error {}

    /// Formats like the app, but an export whose first CPU reading was marked waits until it is released.
    actor Gate {
        private var held: Set<Double> = []
        private var failing: Set<Double> = []
        private var waiting: [Double: CheckedContinuation<Void, Never>] = [:]

        func hold(_ cpu: Double, thenFail fails: Bool = false) {
            held.insert(cpu)
            if fails { failing.insert(cpu) }
        }
        func isHolding(_ cpu: Double) -> Bool { waiting[cpu] != nil }
        func release(_ cpu: Double) { waiting.removeValue(forKey: cpu)?.resume() }

        func format(_ observations: [HistoryObservation]) async throws -> Data {
            if let cpu = observations.first?.cpu, held.remove(cpu) != nil {
                await withCheckedContinuation { waiting[cpu] = $0 }
                if failing.contains(cpu) { throw Failure() }
            }
            return Data(HistoryCSVFormatter.render(observations).utf8)
        }
    }

    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("nodex-exporter-test-\(UUID().uuidString)", isDirectory: true)
    private let gate = Gate()
    private let server = UUID()

    private func makeExporter() -> HistoryExporter {
        HistoryExporter(folder: ExportFolder(root: base)) { [gate] in try await gate.format($0) }
    }

    private func readings(_ cpu: Double...) -> [HistoryObservation] {
        cpu.enumerated().map { index, value in
            HistoryObservation(timestamp: Date(timeIntervalSince1970: Double(index) * 60), cpu: value, memory: nil, disk: nil,
                               temperature: nil, networkRx: nil, networkTx: nil)
        }
    }

    /// Starts export A, whose contents are held back.
    private func startHeld(
        _ exporter: HistoryExporter, _ cpu: Double, named name: String = "day.csv", thenFail: Bool = false
    ) async -> Task<URL, any Error> {
        await gate.hold(cpu, thenFail: thenFail)
        let rows = readings(cpu)
        let export = Task { [server] in try await exporter.export(rows, named: name, serverID: server) }
        while !(await gate.isHolding(cpu)) { await Task.yield() }
        return export
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anExportOfAClosedSheetThatEndsLastChangesNothing(fails: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let exporter = makeExporter()
        let older = await startHeld(exporter, 1, thenFail: fails)
        // The sheet was closed, a reading came in and the user asked again.
        older.cancel()
        let newer = readings(1, 2)
        let url = try await exporter.export(newer, named: "day.csv", serverID: server)
        await gate.release(1)
        await #expect(throws: CancellationError.self) { try await older.value }
        #expect(url.lastPathComponent == "day.csv")
        #expect(try Data(contentsOf: url) == Data(HistoryCSVFormatter.render(newer).utf8))
    }

    /// From one period to another and back. The first export is not cancelled, as when its screen was left.
    @Test(.timeLimit(.minutes(1)))
    func onlyTheLatestOfSeveralExportsCounts() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let exporter = makeExporter()
        let first = await startHeld(exporter, 1)
        let otherPeriod = await startHeld(exporter, 2, named: "week.csv")
        otherPeriod.cancel()  // the period changed back
        let replaced = await startHeld(exporter, 3)
        for cpu in [2.0, 1] { await gate.release(cpu) }
        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await otherPeriod.value }
        // The end of the first one must not hide the running one from the next.
        let url = try await exporter.export(readings(4), named: "day.csv", serverID: server)
        await gate.release(3)
        await #expect(throws: CancellationError.self) { try await replaced.value }
        #expect(try Data(contentsOf: url) == Data(HistoryCSVFormatter.render(readings(4)).utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["day.csv"])
    }

    @Test(.timeLimit(.minutes(1)))
    func anExportNobodyWaitsForWritesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let exporter = makeExporter()
        let export = await startHeld(exporter, 1)
        export.cancel()
        await gate.release(1)
        await #expect(throws: CancellationError.self) { try await export.value }
        #expect(!FileManager.default.fileExists(atPath: base.path))
    }

    /// The failure of the latest export is reported, and the next try works.
    @Test(.timeLimit(.minutes(1)))
    func aFailedExportCanBeTriedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let exporter = makeExporter()
        let failed = await startHeld(exporter, 1, thenFail: true)
        await gate.release(1)
        await #expect(throws: Failure.self) { try await failed.value }
        let url = try await exporter.export(readings(1), named: "day.csv", serverID: server)
        #expect(try Data(contentsOf: url) == Data(HistoryCSVFormatter.render(readings(1)).utf8))
    }

    /// Two windows can export different servers or periods at the same time.
    @Test(.timeLimit(.minutes(1)))
    func exportsOfDifferentFilesDoNotEndEachOther() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let exporter = makeExporter()
        let day = await startHeld(exporter, 1)
        let week = try await exporter.export(readings(2), named: "week.csv", serverID: server)
        let other = try await exporter.export(readings(3), named: "day.csv", serverID: UUID())
        await gate.release(1)
        for (url, cpu) in [(try await day.value, 1.0), (week, 2), (other, 3)] {
            #expect(try Data(contentsOf: url) == Data(HistoryCSVFormatter.render(readings(cpu)).utf8))
        }
    }
}
