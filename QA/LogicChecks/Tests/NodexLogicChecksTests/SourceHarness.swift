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

    private static func compilerInvocation() -> (url: URL, prefixArguments: [String]) {
        let fileManager = FileManager.default
        let xcrun = "/usr/bin/xcrun"
        if fileManager.isExecutableFile(atPath: xcrun) {
            return (URL(fileURLWithPath: xcrun), ["swiftc"])
        }

        let env = "/usr/bin/env"
        if fileManager.isExecutableFile(atPath: env) {
            return (URL(fileURLWithPath: env), ["swiftc"])
        }

        return (URL(fileURLWithPath: "/usr/bin/swiftc"), [])
    }

    static func run(sourceFiles: [String], program: String) throws -> String {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let mainURL = tempDirectory.appendingPathComponent("main.swift")
        try program.write(to: mainURL, atomically: true, encoding: .utf8)

        let binaryURL = tempDirectory.appendingPathComponent("program")
        let compiler = compilerInvocation()
        let compile = Process()
        compile.executableURL = compiler.url
        compile.arguments =
            compiler.prefixArguments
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
