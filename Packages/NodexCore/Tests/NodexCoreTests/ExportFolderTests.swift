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
        let bundle = try exports.writeFolder(["old.txt": Data()], named: "b.nodexbundle", serverID: first)
        #expect(try exports.writeFolder(["new.txt": Data()], named: "b.nodexbundle", serverID: first).path == bundle.path)
        #expect(try files.contentsOfDirectory(atPath: bundle.path) == ["new.txt"])

        exports.remove(serverID: first)
        #expect(!files.fileExists(atPath: report.path))
        #expect(!files.fileExists(atPath: bundle.path))
        #expect(try String(contentsOf: other, encoding: .utf8) == "two")

        exports.removeAll()
        #expect(!files.fileExists(atPath: other.path))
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
