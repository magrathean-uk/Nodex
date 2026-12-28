import Foundation
import Testing

/// The fixture that the shell tests stand on.
@Suite(.shellRunDiagnostics)
struct ShellFixtureTests {
    /// Many shells start while stand-ins are written. Their size keeps the files open for long enough that a
    /// stand-in written by this process is found busy in nearly every run on Linux.
    @Test func eachFixtureRunsItsOwnStandInsUnderLoad() async throws {
        let padding = String(repeating: "# padding padding padding padding\n", count: 30_000)
        let folders = try await withThrowingTaskGroup(of: String.self) { group in
            for number in 0..<48 {
                group.addTask {
                    let fixture = try ShellFixture("load", standIns: ["tool": "echo \(number)\nexit 0\n\(padding)"])
                    defer { fixture.remove() }
                    let run = try fixture.run("tool; tool")
                    #expect(run.output == "\(number)\n\(number)\n" && run.status == 0, "\(run)")
                    return fixture.folder.path
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(folders).count == 48)
        #expect(folders.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    /// The command hides the failure, as many of the real ones do, so only the check can tell.
    @Test func aStandInThatDoesNotStartIsTheFaultOfTheFixture() throws {
        let fixture = try ShellFixture("broken", standIns: ["docker": "exit 0"])
        defer { fixture.remove() }
        let file = fixture.programs.appendingPathComponent("docker").path
        #expect(try fixture.run("docker 2>/dev/null || echo refused").output.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        let error = try #require(throws: ShellFixture.NotReady.self) {
            try fixture.run("docker 2>/dev/null || echo refused")
        }
        #expect(error.description.contains("stand-in for docker did not start. The shell exited with status 12"))
    }

    #if os(Linux)
    @Test func aStandInThatIsStillOpenForWritingIsNamedAsBusy() throws {
        let fixture = try ShellFixture("busy", standIns: ["docker": "exit 0"])
        defer { fixture.remove() }
        let writer = try FileHandle(forWritingTo: fixture.programs.appendingPathComponent("docker"))
        defer { try? writer.close() }
        let error = try #require(throws: ShellFixture.NotReady.self) { try fixture.run("docker") }
        #expect(error.description.contains("status 126") && error.description.contains("Text file busy"))
    }
    #endif

    @Test func aProgramThatHidesTheStandInIsNoticed() throws {
        var fixture = try ShellFixture("hidden")
        defer { fixture.remove() }
        try fixture.add("exit", "echo never")
        #expect(throws: ShellFixture.NotReady.self) { try fixture.run("true") }
    }

    @Test func aRunSaysHowTheShellEnded() throws {
        let fixture = try ShellFixture("ended")
        defer { fixture.remove() }
        let failed = try fixture.run("echo some; echo 'no such unit' >&2; exit 3")
        #expect(
            failed.description
                == #"The shell exited with status 3. Errors: "no such unit\n". Output: "some\n"."#)
        #expect(try fixture.run("kill -9 $$").description.hasPrefix("The shell was ended by signal 9."))
        let merged = try fixture.run("echo out; echo err >&2", mergingErrors: true)
        #expect(merged.output == "out\nerr\n" && merged.errors.isEmpty)
        #expect(ShellRunLog.current?.lines.count == 3)
    }
}
