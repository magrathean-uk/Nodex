import Foundation
import Testing

/// A disposable folder with stand-ins for server programs, and a real shell that finds them first.
///
/// A child shell writes the stand-ins. The suites start processes in parallel, and a process that starts while this
/// one has a stand-in open for writing holds a copy of that descriptor for a moment. Linux then refuses to run the
/// stand-in ("Text file busy", status 126), the shell may go on to the real program of that name, and the policy
/// under test gets the blame.
struct ShellFixture {
    /// The fixture is at fault, not the policy under test.
    struct NotReady: Error, CustomStringConvertible {
        let description: String
    }

    struct Run: CustomStringConvertible {
        let output: String
        /// Empty when the run sends its errors to the output.
        let errors: String
        let status: Int32
        let reason: Process.TerminationReason

        var description: String {
            let end = reason == .exit ? "exited with status \(status)" : "was ended by signal \(status)"
            return "The shell \(end). Errors: \(Self.excerpt(errors)) Output: \(Self.excerpt(output))"
        }

        private static func excerpt(_ text: String) -> String {
            text.isEmpty ? "none." : "\(text.prefix(600).debugDescription)\(text.count > 600 ? " (cut)" : "")."
        }
    }

    /// For the files of a test. The stand-ins are in `programs`, which is what goes on PATH.
    let folder: URL
    let programs: URL
    private var standIns: [String] = []

    private static let checkVariable = "NODEX_STAND_IN_CHECK"

    init(_ label: String, standIns: [String: String] = [:]) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-\(label)-\(UUID().uuidString)", isDirectory: true)
        programs = folder.appendingPathComponent("programs", isDirectory: true)
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        do {
            for (name, body) in standIns { try add(name, body) }
        } catch {
            remove()
            throw error
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Adds a program that runs `body` in sh. Asked by `checkStandIns`, it only says where it is.
    mutating func add(_ name: String, _ body: String) throws {
        let script = "#!/bin/sh\n[ -n \"$\(Self.checkVariable)\" ] && { echo \"$0\"; exit 0; }\n\(body)\n"
        let written = try start(
            ["-c", "cat > \"$1\" && chmod 755 \"$1\"", "sh", programs.appendingPathComponent(name).path],
            environment: ["PATH": "/usr/bin:/bin"], input: script)
        guard written.reason == .exit, written.status == 0 else {
            throw NotReady(description: "The stand-in for \(name) was not written. \(written)")
        }
        standIns.append(name)
    }

    /// Runs a command in sh. PATH holds the stand-ins and then `path`.
    func run(
        _ command: String, path: [String] = [], environment: [String: String] = [:], input: String? = nil,
        mergingErrors: Bool = false
    ) throws -> Run {
        var environment = environment
        environment["PATH"] = ([programs.path] + path).joined(separator: ":")
        try checkStandIns(environment)
        let run = try start(["-c", command], environment: environment, input: input, mergingErrors: mergingErrors)
        ShellRunLog.current?.add(run)
        return run
    }

    /// Each stand-in must start, and be the program that the shell finds under its name. It is started by its path,
    /// because by its name the shell could run the real program instead.
    private func checkStandIns(_ environment: [String: String]) throws {
        let environment = environment.merging([Self.checkVariable: "1"]) { $1 }
        for name in standIns {
            let path = programs.appendingPathComponent(name).path
            let answer = try start(["-c", "\"$1\" && command -v \"$2\"", "sh", path, name], environment: environment)
            guard answer.reason == .exit, answer.status == 0, answer.output == "\(path)\n\(path)\n" else {
                throw NotReady(description: "The stand-in for \(name) did not start or was not found. \(answer)")
            }
        }
    }

    private func start(
        _ arguments: [String], environment: [String: String], input: String? = nil, mergingErrors: Bool = false
    ) throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        // A file, because a second pipe could fill up while the first is read.
        let errors = folder.appendingPathComponent("errors")
        try Data().write(to: errors)
        let errorHandle = try FileHandle(forWritingTo: errors)
        defer { try? errorHandle.close() }
        if mergingErrors { process.standardError = output } else { process.standardError = errorHandle }
        let typed = Pipe()
        if input != nil { process.standardInput = typed }
        try process.run()
        if let input {
            typed.fileHandleForWriting.write(Data(input.utf8))
            try typed.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            output: String(decoding: data, as: UTF8.self),
            errors: String(decoding: try Data(contentsOf: errors), as: UTF8.self),
            status: process.terminationStatus, reason: process.terminationReason)
    }
}

/// The shell runs of one test case.
final class ShellRunLog: @unchecked Sendable {
    @TaskLocal static var current: ShellRunLog?

    private let lock = NSLock()
    private var runs: [String] = []

    func add(_ run: ShellFixture.Run) { lock.withLock { runs.append(run.description) } }
    var lines: [String] { lock.withLock { runs } }
}

/// Adds how each shell ended, and what it printed, to every failure of a test.
struct ShellRunDiagnostics: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let log = ShellRunLog()
        let handler = IssueHandlingTrait.compactMapIssues { issue in
            var issue = issue
            issue.comments += log.lines.map { Comment(rawValue: $0) }
            return issue
        }
        try await ShellRunLog.$current.withValue(log) {
            try await handler.provideScope(for: test, testCase: testCase, performing: function)
        }
    }
}

extension Trait where Self == ShellRunDiagnostics {
    static var shellRunDiagnostics: Self { Self() }
}
