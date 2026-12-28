import Foundation
import Testing

/// The runtime tests guard against waits that never end, so the harness must turn one into a failure.
struct SourceHarnessTests {
    @Test func aProgramThatNeverEndsFailsWithWhatItPrinted() {
        do {
            _ = try SourceHarness.run(
                sourceFiles: [], program: "print(\"waiting for nothing\")\nwhile true { sleep(1) }", limit: 10)
            Issue.record("the program ended")
        } catch {
            #expect("\(error)".contains("stopped after 10 seconds"))
            #expect("\(error)".contains("waiting for nothing"))
        }
    }

    /// More than a pipe holds, on both outputs.
    @Test func longOutputDoesNotBlockTheProgram() throws {
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
            let line = String(repeating: "x", count: 99) + "\\n"
            for _ in 0..<2_000 {
                print(line, terminator: "")
                FileHandle.standardError.write(Data(line.utf8))
            }
            """)
        #expect(output.utf8.count == 400_000)
    }

    /// A program that calls `exit` never reaches its own `defer`, so the harness removes what it made. Each program
    /// leaves a file in a folder that it made read-only.
    @Test(arguments: [("print(\"made\")\nexit(0)", "made"), ("exit(3)", nil), ("missingFunction()", nil)])
    func nothingAProgramMadeStaysBehind(ending: String, output: String?) throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-harness-parent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let program = """
            try Data("row".utf8).write(to: harnessDirectory.appendingPathComponent("Nodex.store"))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: harnessDirectory.path)
            \(ending)
            """
        let result = try? SourceHarness.run(sourceFiles: [], program: program, in: parent)
        #expect(result?.trimmingCharacters(in: .newlines) == output)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == [])
    }

    /// Only the harness makes folders for the programs, so none names the system's temporary directory.
    @Test func noProgramMakesItsOwnTemporaryDirectory() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: tests, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        func uses(_ code: String) -> Int { code.components(separatedBy: ".temporaryDirectory").count - 1 }
        for file in files where file.lastPathComponent != "SourceHarnessTests.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let inPrograms = try uses(SourceScan.stripComments(text)) - uses(SourceScan.stripCommentsAndStrings(text))
            #expect(inPrograms == 0, "\(file.lastPathComponent): use harnessDirectory in the program")
        }
    }

    @Test func aValueIsWorkedOutOncePerKeyAlsoWhenManyAskAtOnce() async throws {
        let values = OncePerKey<Int>()
        let builds = OncePerKeyBuilds()
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for ask in 0..<40 {
                group.addTask { try values.value(for: "key \(ask % 2)") { builds.add(); usleep(20_000); return ask } % 2 == ask % 2 }
            }
            for try await isOwnKey in group { #expect(isOwnKey) }
        }
        #expect(builds.count == 2)

        struct Failed: Error {}
        for _ in 0..<2 {
            #expect(throws: Failed.self) { try values.value(for: "broken") { builds.add(); throw Failed() } }
        }
        #expect(builds.count == 3)
    }
}

private final class OncePerKeyBuilds: @unchecked Sendable {
    private let lock = NSLock()
    private var builds = 0
    func add() { lock.withLock { builds += 1 } }
    var count: Int { lock.withLock { builds } }
}

/// The scanner that cuts declarations out of the app's sources for the programs.
struct DeclarationScannerTests {
    private static let source = SourceScan.Source(#"""
        // func send(_ old: Int) { }
        /* func send(_ older: Int) { /* nested } */ } */
        struct Shell {
            func send(_ line: String) {
                /* a brace in a block comment } /* and a nested one } */ } */
                print("a brace } in a string, \(line.map { "}\($0)" } ?? "}")") // }
                let raw = """
                    }}} "quoted" }
                    """
            }
            func send(_ data: [UInt8]) { if data.isEmpty { return } }
        }
        func open() { if true { }
        /* } */
        """#)

    @Test func everyOverloadIsCutThroughItsOwnBrace() throws {
        let found = Self.source.declarations("func send(").map { $0 ?? "unbalanced" }
        try #require(found.count == 2, "\(found)")
        #expect(found[0].hasPrefix("func send(_ line: String) {\n"))
        #expect(found[0].hasSuffix("\"quoted\" }\n            \"\"\"\n    }"), "\(found[0])")
        #expect(found[1] == "func send(_ data: [UInt8]) { if data.isEmpty { return } }")
        #expect(Self.source.declarations("func send(", limit: 1) == [found[0]])
    }

    @Test func aDeclarationWithoutItsBraceIsReportedAndACommentedOneIsNotFound() {
        #expect(Self.source.declarations("func open()") == [nil])
        #expect(SourceScan.Source("struct Shell { var count: Int }").declarations("var count") == [nil])
        #expect(Self.source.declarations("func send(_ old") == [])
        #expect(Self.source.declarations("nested }") == [])
        #expect(throws: SourceHarnessError.self) {
            try SourceHarness.declaration("func thatNobodyWrote(", in: "Nodex/Models/Models.swift")
        }
    }
}
