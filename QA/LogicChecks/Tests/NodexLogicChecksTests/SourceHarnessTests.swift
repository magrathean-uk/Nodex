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

    /// One of two source files is a pipe without a writer: the compiler waits for it for good. With two files it starts
    /// frontends, and those have to end with it.
    @Test func aCompilerThatNeverEndsIsStoppedWithWhatItStarted() throws {
        try Self.withPipe { pipe in
            let other = pipe.deletingLastPathComponent().appendingPathComponent("other.swift")
            try "let other = 1\n".write(to: other, atomically: true, encoding: .utf8)
            let error = #expect(throws: SourceHarnessError.self) {
                try SourceHarness.runCompiler(
                    ["-emit-library", other.path, pipe.path, "-o", pipe.path + ".library"], within: 10)
            }
            #expect(error?.description.contains("swiftc was stopped after 10 seconds") == true)
        }
    }

    /// `set -m` gives the child a process group of its own.
    @Test func aShellThatNeverEndsIsStoppedWithWhatItStarted() throws {
        try Self.withPipe { pipe in
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/bash")
            shell.arguments = ["-c", "set -m; echo out; echo error >&2; cat '\(pipe.path)' & wait; echo late"]
            let error = #expect(throws: SourceHarnessError.self) { try SourceHarness.outputs(of: shell, within: 3) }
            #expect(error?.description.hasSuffix("stopped after 3 seconds without an end\nout\nerror\n") == true)
        }
    }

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

    /// More than a pipe holds, on both outputs. Every line is another one, so that a lost, repeated or moved one shows.
    @Test func longOutputDoesNotBlockTheProgram() throws {
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
            for index in 0..<2_000 {
                print("output \\(index) " + String(repeating: "x", count: 99))
                FileHandle.standardError.write(Data(("error \\(index) " + String(repeating: "y", count: 99) + "\\n").utf8))
            }
            """)
        let printed = (0..<2_000).map { "output \($0) " + String(repeating: "x", count: 99) + "\n" }.joined()
        let errors = (0..<2_000).map { "error \($0) " + String(repeating: "y", count: 99) + "\n" }.joined()
        #expect(printed.utf8.count > 200_000 && errors.utf8.count > 200_000)
        // Not `output == …`, which would print all of it when it fails.
        let isExact = output == printed + errors
        #expect(isExact, "\(output.utf8.count) bytes, or in another order")
    }
}
