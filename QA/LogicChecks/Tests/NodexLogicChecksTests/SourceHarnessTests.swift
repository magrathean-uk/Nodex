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

    /// A source file that is a pipe without a writer: the compiler waits for it for good. What the compiler started
    /// ends with it, so nobody waits at the pipe afterwards.
    @Test func aCompilerThatNeverEndsIsStoppedWithWhatItStarted() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-\(UUID().uuidString).swift")
        try #require(mkfifo(source.path, 0o600) == 0)
        defer { try? FileManager.default.removeItem(at: source) }
        let error = #expect(throws: SourceHarnessError.self) {
            try SourceHarness.runCompiler(["-typecheck", source.path], within: 10)
        }
        #expect(error?.description.contains("swiftc was stopped after 10 seconds") == true)
        #expect(Self.nobodyReads(source))
    }

    @Test func aShellThatNeverEndsIsStoppedWithWhatItStarted() throws {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-\(UUID().uuidString)")
        try #require(mkfifo(input.path, 0o600) == 0)
        defer { try? FileManager.default.removeItem(at: input) }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "echo out; echo error >&2; cat '\(input.path)'; echo late"]
        let error = #expect(throws: SourceHarnessError.self) { try SourceHarness.outputs(of: shell, within: 3) }
        #expect(error?.description.hasSuffix("stopped after 3 seconds without an end\nout\nerror\n") == true)
        #expect(Self.nobodyReads(input))
    }

    /// Opening a named pipe for writing without waiting fails as long as no process has it open for reading, or
    /// waits to. A killed process may take a moment to go.
    private static func nobodyReads(_ pipe: URL) -> Bool {
        for _ in 0..<100 {
            let descriptor = open(pipe.path, O_WRONLY | O_NONBLOCK)
            if descriptor < 0 { return errno == ENXIO }
            close(descriptor)
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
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
