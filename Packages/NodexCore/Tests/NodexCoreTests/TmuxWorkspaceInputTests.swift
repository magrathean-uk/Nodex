import Foundation
import Testing

import NodexCore

/// Text sent to the tmux workspace travels as terminal input. The command that types it runs here in a real shell,
/// with a stand-in for tmux that records its arguments and what it reads.
struct TmuxWorkspaceInputTests {
    private struct Recorded {
        let arguments: String
        let pasted: String?
        let status: Int32
    }

    private func run(_ command: String, typing line: String, sessionExists: Bool = true, canCreate: Bool = true) throws -> Recorded {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("nodex-tmux-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let log = directory.appendingPathComponent("arguments")
        let pasted = directory.appendingPathComponent("pasted")
        let stub = directory.appendingPathComponent("tmux")
        try """
            #!/bin/sh
            echo "$*" >> '\(log.path)'
            case "$*" in
            *load-buffer*) cat > '\(pasted.path)' ;;
            has-session*) exit \(sessionExists ? 0 : 1) ;;
            new-session*) exit \(canCreate ? 0 : 1) ;;
            esac
            """.write(to: stub, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["PATH": "\(directory.path):/usr/bin:/bin"]
        let input = Pipe()
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        return Recorded(
            arguments: (try? String(contentsOf: log, encoding: .utf8)) ?? "",
            pasted: try? String(contentsOf: pasted, encoding: .utf8),
            status: process.terminationStatus
        )
    }

    /// tmux takes a `;` at the end of an argument as its own separator, and a process list shows every argument.
    @Test(arguments: [
        "find . -exec ls {} \\;", "date;", "-l foo", "echo 'a b' \"$HOME\" `id`", "  two  spaces", "caf\u{E9} \u{4E2D}",
    ])
    func theTextReachesTmuxUnchangedAndIsNoArgument(_ text: String) throws {
        let command = TmuxWorkspacePolicyLogic.sendTextCommand(sessionName: "nodex_main", submit: true, clearingLine: false)
        let sent = try run(command, typing: text)
        // The newline is the Enter: text and Enter are one paste, so neither arrives without the other.
        #expect(sent.pasted == text + "\n")
        #expect(sent.status == 0)
        #expect(sent.arguments == """
            has-session -t nodex_main
            has-session -t nodex_main ; load-buffer - ; paste-buffer -d -t nodex_main

            """)
    }

    @Test func anInsertedTextHasNoEnterAndTheNextSendClearsItFirst() throws {
        let insert = TmuxWorkspacePolicyLogic.sendTextCommand(sessionName: "n", submit: false, clearingLine: false)
        #expect(try run(insert, typing: "uptime").pasted == "uptime")
        let replace = TmuxWorkspacePolicyLogic.sendTextCommand(sessionName: "n", submit: true, clearingLine: true)
        #expect(try run(replace, typing: "ls").arguments.contains("send-keys -t n C-u ; load-buffer - ; paste-buffer -d -t n"))
    }

    @Test func aMissingSessionIsCreatedAndAFailureTypesNothing() throws {
        let command = TmuxWorkspacePolicyLogic.sendTextCommand(sessionName: "n", submit: true, clearingLine: false)
        let created = try run(command, typing: "ls", sessionExists: false)
        #expect(created.arguments.contains("new-session -d -s n\n"))
        #expect(created.pasted == "ls\n")
        let failed = try run(command, typing: "ls", sessionExists: false, canCreate: false)
        #expect(failed.pasted == nil)
        #expect(failed.status != 0)
    }

    /// The runner types the command as one shell line, and the line behind it must be the text.
    @Test func theCommandIsOneLine() {
        for submit in [false, true] {
            let command = TmuxWorkspacePolicyLogic.sendTextCommand(sessionName: "n", submit: submit, clearingLine: submit)
            #expect(!command.contains("\n"))
            #expect(command.hasPrefix("{ head -n 1 "))
        }
    }

    @Test func onlyOnePlainLineWithinTheTerminalLimitIsAccepted() {
        #expect(TmuxWorkspacePolicyLogic.problem(withText: "echo\ta") == nil)
        #expect(TmuxWorkspacePolicyLogic.problem(withText: String(repeating: "x", count: 4_000)) == nil)
        for text in ["", String(repeating: "x", count: 4_001), "a\nb", "a\0b", "a\u{3}b", "a\u{4}", "a\u{7F}b"] {
            #expect(TmuxWorkspacePolicyLogic.problem(withText: text) != nil, "\(text.prefix(4).debugDescription)")
        }
    }
}
