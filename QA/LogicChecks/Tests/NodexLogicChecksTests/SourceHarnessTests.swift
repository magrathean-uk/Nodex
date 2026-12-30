import Foundation
import Testing

/// The runtime tests guard against waits that never end, so the harness must turn one into a failure.
struct SourceHarnessTests {
    /// Runs `body` with a named pipe that nobody writes to, and expects that no process with the pipe in its arguments
    /// is left. Asks `ps`, because opening the pipe would let a waiting process go on and end. A killed one may take a
    /// moment to go.
    private static func withPipe(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-stalled-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pipe = directory.appendingPathComponent("pipe.swift")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        try body(pipe)
        var left: [String] = []
        for _ in 0..<50 {
            left = try SourceHarness.runningProcesses().map(\.command).filter { $0.contains(directory.lastPathComponent) }
            if left.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        #expect(left.isEmpty)
    }

    @Test func parenthesesInInterpolatedStringsAndCommentsDoNotHideFollowingCode() throws {
        let source = #"""
            let text = "\(format("(", /* ) */ value))"
            // removed comment
            let sentinel = true
            """#
        let withoutComments = try SourceScan.stripComments(source)
        #expect(withoutComments.contains(#"let text = "\(format("(", /* ) */ value))""#))
        #expect(!withoutComments.contains("removed comment"))
        let withoutLiterals = SourceScan.stripCommentsAndStrings(source)
        #expect(!withoutLiterals.contains("format("))
        #expect(withoutLiterals.contains("let sentinel = true"))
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
}
