import Foundation
import Testing

@testable import NodexCore

struct LoginShellPolicyTests {
    private static func run(_ path: String, _ arguments: [String]) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (text, process.terminationStatus)
    }

    /// A script with every character that some login shell treats in its own way, run by each one installed here.
    @Test func aScriptRunsUnchangedUnderEveryLoginShell() throws {
        let script = """
            value='it is "quoted"!'
            for word in a b; do
              printf '%s \\\\ %s\\n' "$word" "$value" # a comment
            done
            printf '%s\\n' 'x.y' | grep -Eq '^x\\.y$' && echo matched
            exit 3
            """
        let shells: [(String, [String])] = [
            ("/bin/sh", ["-c"]), ("/bin/bash", ["-c"]), ("/bin/dash", ["-c"]), ("/bin/zsh", ["-f", "-c"]),
            ("/bin/tcsh", ["-f", "-c"]), ("/bin/csh", ["-f", "-c"]), ("/usr/bin/tcsh", ["-f", "-c"]),
            ("/usr/bin/fish", ["-c"]), ("/opt/homebrew/bin/fish", ["-c"]),
        ]
        for (path, arguments) in shells where FileManager.default.isExecutableFile(atPath: path) {
            let result = try Self.run(path, arguments + [LoginShellPolicy.portableScript(script)])
            #expect(
                result.output == "a \\ it is \"quoted\"!\nb \\ it is \"quoted\"!\nmatched\n", "\(path): \(result.output)")
            #expect(result.status == 3, "\(path)")
        }
    }

    /// The line that asks for the hand-over must not contain the end marker as the runner looks for it: a shell
    /// that echoes its input would end the wait before the new shell reads.
    @Test func theHandOverLineDoesNotLookLikeItsOwnAnswer() {
        let line = LoginShellPolicy.handOverLine(begin: "BEGIN__", end: "END__")
        #expect(!line.contains("END__:"))
        #expect(!line.contains("\n"))
    }

    @Test func aLineEndingSplitBetweenChunksIsOneLineBreak() {
        var endings = TerminalLineEndings()
        #expect(endings.normalize("one\r") == "one")
        #expect(endings.normalize("\ntwo\r\n") == "\ntwo\n")
        #expect(endings.normalize("50%\r") == "50%")
        #expect(endings.normalize("100%\r\r\n") == "\n100%\n\n")
        #expect(endings.normalize("held\r") == "held")
        endings.reset()
        #expect(endings.normalize("new shell") == "new shell")
    }
}
