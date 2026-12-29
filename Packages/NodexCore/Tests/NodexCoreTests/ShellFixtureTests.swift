import Foundation
import Testing

/// The fixture that the shell tests stand on.
@Suite(.shellRunDiagnostics)
struct ShellFixtureTests {
    @Test func eachFixtureRunsItsOwnStandInsUnderLoad() async throws {
        let folders = try await withThrowingTaskGroup(of: String.self) { group in
            for number in 0..<48 {
                group.addTask {
                    let fixture = try ShellFixture("load", standIns: ["tool": "echo \(number)"])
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
        #expect(error.description.contains("stand-in for docker did not start or was not found. The shell exited with status 126"))
    }

    #if os(Linux)
    /// The race itself is too rare to wait for. This looks for its cause: a stand-in that this process has open,
    /// which a process started at that moment would inherit. The size keeps a file open long enough to be seen.
    @Test func thisProcessNeverHasAStandInOpen() throws {
        var fixture = try ShellFixture("open")
        defer { fixture.remove() }
        let watch = OpenFileWatch(fixture.programs)
        watch.start()
        defer { _ = watch.stop() }
        try fixture.add("tool", "exit 0\n" + String(repeating: "# padding padding padding padding\n", count: 500_000))
        #expect(watch.stop() == [])
        #expect(try fixture.run("tool").status == 0)

        // The watch does see a file that is open.
        let control = OpenFileWatch(fixture.programs)
        let writer = try FileHandle(forWritingTo: fixture.programs.appendingPathComponent("tool"))
        defer { try? writer.close() }
        control.start()
        #expect(control.stop().count == 1)
    }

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

#if os(Linux)
/// Collects the files below a folder that this process has open.
private final class OpenFileWatch: @unchecked Sendable {
    private let folder: String
    private let lock = NSLock()
    private let ended = DispatchSemaphore(value: 0)
    private var seen: Set<String> = []
    private var stopped = false

    /// The system reports paths without symbolic links, so only the two last names of the folder are compared.
    init(_ folder: URL) { self.folder = "/" + folder.pathComponents.suffix(2).joined(separator: "/") + "/" }

    func start() {
        let began = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            began.signal()
            repeat { look() } while !lock.withLock({ stopped })
            ended.signal()
        }
        began.wait()
    }

    func stop() -> Set<String> {
        if !lock.withLock({ let was = stopped; stopped = true; return was }) { ended.wait() }
        return lock.withLock { seen }
    }

    private func look() {
        let files = FileManager.default
        for descriptor in (try? files.contentsOfDirectory(atPath: "/proc/self/fd")) ?? [] {
            guard let path = try? files.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(descriptor)"),
                path.contains(folder) else { continue }
            _ = lock.withLock { seen.insert(path) }
        }
    }
}
#endif
