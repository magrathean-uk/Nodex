import Foundation
import Testing
@testable import NodexCore

struct SupportBundleCommandTests {
    /// The archive must not be packed into itself: GNU tar then fails now and then ("file changed as we read it").
    /// The journal must not be in it either, because nothing redacts an archive.
    @Test
    func archiveHoldsTheFactsButNeitherItselfNorTheJournal() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("nodex-bundle-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }

        let base64 = try run(["/bin/sh", "-c", SupportBundleCommandBuilder.archiveCommand(includeDocker: false)])
        let archive = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
        let url = dir.appendingPathComponent("bundle.tgz")
        try archive.write(to: url)
        let listing = String(decoding: try run(["/usr/bin/env", "tar", "-tzf", url.path]), as: UTF8.self)
        let names = Set(listing.split(whereSeparator: \.isNewline).map { $0.replacingOccurrences(of: "./", with: "") })
        #expect(names.contains("manifest.txt"), "\(names)")
        #expect(names.contains("df.txt"), "\(names)")
        #expect(!names.contains { $0.hasSuffix(".tgz") || $0.contains("journal") }, "\(names)")
    }

    @Test
    func journalIsRedactedInItsOwnFileAndOnlyWhenChosen() throws {
        let without = SupportBundleAttachmentPolicy.attachments(diagnosticsReport: "report", actionTranscripts: [])
        #expect(!without.contains { $0.relativePath.contains("journal") })

        let raw = """
            Dec 01 10:00:00 host app[1]: DB_PASSWORD=fixture-one Authorization: Bearer fixture-two
            Dec 01 10:00:01 host app[1]: fetch https://user:fixture-three@example.com/ authSecret=fixture-four
            Dec 01 10:00:02 host sudo[1]: COMMAND=/usr/bin/mysql --password=abc,fixture-five --host=db
            """
        let with = SupportBundleAttachmentPolicy.attachments(
            diagnosticsReport: "report", actionTranscripts: [], journal: raw)
        let journal = try #require(with.first { $0.relativePath == "nodex-server-journal.txt" })
        #expect(!journal.contents.contains("fixture-"), "\(journal.contents)")
        #expect(journal.contents.contains("Dec 01 10:00:01 host app[1]: fetch"))

        let empty = SupportBundleAttachmentPolicy.attachments(
            diagnosticsReport: "report", actionTranscripts: [], journal: " \n")
        #expect(empty.last?.contents == "The server returned no journal lines.\n")
    }

    private func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
}
