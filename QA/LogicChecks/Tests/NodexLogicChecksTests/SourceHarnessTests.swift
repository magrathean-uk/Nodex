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
}
