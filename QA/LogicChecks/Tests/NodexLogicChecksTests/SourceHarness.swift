import Foundation
import Testing

enum SourceHarnessError: Error, CustomStringConvertible {
    case compileFailed(String)
    case runFailed(String)

    var description: String {
        switch self {
        case .compileFailed(let output):
            return "swiftc failed:\n\(output)"
        case .runFailed(let output):
            return "compiled program failed:\n\(output)"
        }
    }
}

struct SourceHarness {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func repoFile(_ relativePath: String) -> URL {
        repoRoot.appendingPathComponent(relativePath)
    }

    static func run(sourceFiles: [String], program: String) throws -> String {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let mainURL = tempDirectory.appendingPathComponent("main.swift")
        try program.write(to: mainURL, atomically: true, encoding: .utf8)

        let binaryURL = tempDirectory.appendingPathComponent("program")
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compile.arguments =
            ["swiftc"]
            + sourceFiles.map { repoFile($0).path }
            + [mainURL.path, "-o", binaryURL.path]

        let compileStdout = Pipe()
        let compileStderr = Pipe()
        compile.standardOutput = compileStdout
        compile.standardError = compileStderr
        try compile.run()
        compile.waitUntilExit()

        let compileOutput =
            (String(data: compileStdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            + (String(data: compileStderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        if compile.terminationStatus != 0 {
            throw SourceHarnessError.compileFailed(compileOutput)
        }

        let run = Process()
        run.executableURL = binaryURL
        let runStdout = Pipe()
        let runStderr = Pipe()
        run.standardOutput = runStdout
        run.standardError = runStderr
        try run.run()
        run.waitUntilExit()

        let runOutput =
            (String(data: runStdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            + (String(data: runStderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        if run.terminationStatus != 0 {
            throw SourceHarnessError.runFailed(runOutput)
        }
        return runOutput
    }
}
