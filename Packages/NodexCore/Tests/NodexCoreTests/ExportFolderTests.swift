import Foundation
import Testing
@testable import NodexCore

struct ExportFolderTests {
    @Test
    func exportsGoWithTheirServerAndWithAReset() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("nodex-export-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: base) }
        let exports = ExportFolder(root: base.appendingPathComponent("exports", isDirectory: true))
        let first = UUID()
        let second = UUID()

        let report = try exports.write(Data("one".utf8), named: "report.txt", serverID: first)
        let other = try exports.write(Data("two".utf8), named: "report.txt", serverID: second)
        let bundle = try exports.writeFolder(["old.txt": Data()], named: "b.nodexbundle", serverID: first, request: 1)
        #expect(try files.contentsOfDirectory(atPath: bundle.path) == ["old.txt"])

        exports.remove(serverID: first)
        #expect(!files.fileExists(atPath: report.path))
        #expect(!files.fileExists(atPath: bundle.path))
        #expect(try String(contentsOf: other, encoding: .utf8) == "two")

        exports.removeAll()
        #expect(!files.fileExists(atPath: other.path))
    }

    /// Requests can end in another order than they began.
    @Test
    func aNewerFolderReplacesTheEarlierOnesAndALateRequestChangesNothing() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("nodex-export-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: base) }
        let exports = ExportFolder(root: base)
        let server = UUID()
        func write(_ file: String, request: Int, to id: UUID) throws -> URL {
            try exports.writeFolder([file: Data()], named: "b.nodexbundle", serverID: id, request: request)
        }
        func left() throws -> [String] {
            try files.contentsOfDirectory(atPath: base.appendingPathComponent(server.uuidString).path).sorted()
        }
        let report = try exports.write(Data(), named: "report.txt", serverID: server)
        let first = try write("1.txt", request: 1, to: server)
        let third = try write("3.txt", request: 3, to: server)
        #expect(first.path != third.path && first.lastPathComponent == third.lastPathComponent)
        #expect(!files.fileExists(atPath: first.path))
        #expect(throws: ExportFolder.Superseded.self) { try write("2.txt", request: 2, to: server) }
        #expect(try files.contentsOfDirectory(atPath: third.path) == ["3.txt"])
        #expect(try left() == ["report.txt", "request-3"])

        // A file that cannot be written: its folder does not exist.
        #expect(throws: (any Error).self) { try write("no-such-folder/4.txt", request: 4, to: server) }
        #expect(try left() == ["report.txt", "request-3"], "a failed request leaves nothing and removes nothing")
        // Other servers and single files stay.
        let other = try write("5.txt", request: 5, to: UUID())
        _ = try write("6.txt", request: 6, to: server)
        #expect(files.fileExists(atPath: other.path) && files.fileExists(atPath: report.path))
        #expect(try left() == ["report.txt", "request-6"])
    }

    @Test
    func exportsOfEarlierVersionsAreFoundAmongOtherFiles() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("nodex-export-test-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        let names = [
            "nodex-diagnostics.txt", "nodex-support-web-1234.nodexbundle", "nodex-history-web-24h.csv",
            "nodex-exports", "unrelated.csv",
        ]
        for name in names { try Data().write(to: base.appendingPathComponent(name)) }

        ExportFolder(root: base.appendingPathComponent("nodex-exports")).removeLooseExports(in: base)
        #expect(Set(try files.contentsOfDirectory(atPath: base.path)) == ["nodex-exports", "unrelated.csv"])
    }
}
