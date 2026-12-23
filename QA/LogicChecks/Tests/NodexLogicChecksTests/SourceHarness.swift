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

    private static func compilerInvocation(_ compiler: String) -> (url: URL, prefixArguments: [String]) {
        let fileManager = FileManager.default
        let xcrun = "/usr/bin/xcrun"
        if fileManager.isExecutableFile(atPath: xcrun) {
            return (URL(fileURLWithPath: xcrun), [compiler])
        }

        let env = "/usr/bin/env"
        if fileManager.isExecutableFile(atPath: env) {
            return (URL(fileURLWithPath: env), [compiler])
        }

        return (URL(fileURLWithPath: "/usr/bin/\(compiler)"), [])
    }

    /// NodexCore built once per test process as a static library, so app sources
    /// that import NodexCore can be compiled by `run(sourceFiles:program:linkNodexCore:)`.
    private static let nodexCoreBuild: Result<URL, any Error> = Result { try buildNodexCore() }

    private static func buildNodexCore() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourcesDirectory = repoFile("Packages/NodexCore/Sources/NodexCore")
        let sources = try FileManager.default
            .contentsOfDirectory(at: sourcesDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .map(\.path)
            .sorted()
        let (status, output) = try runCompiler(
            ["-parse-as-library", "-emit-library", "-static", "-emit-module", "-module-name", "NodexCore"]
                + sources
                + [
                    "-o", directory.appendingPathComponent("libNodexCore.a").path,
                    "-emit-module-path", directory.appendingPathComponent("NodexCore.swiftmodule").path,
                ]
        )
        if status != 0 {
            throw SourceHarnessError.compileFailed(output)
        }
        return directory
    }

    /// Compiles the app's C sources to object files in `directory`, for `run(sourceFiles:)`.
    static func compileC(_ sourceFiles: [String], into directory: URL) throws -> [String] {
        try sourceFiles.map { path in
            let source = repoFile(path)
            let object = directory.appendingPathComponent(source.lastPathComponent + ".o").path
            let (status, output) = try runCompiler(
                ["-c", "-I", source.deletingLastPathComponent().appendingPathComponent("include").path, source.path, "-o", object],
                compiler: "clang")
            guard status == 0 else { throw SourceHarnessError.compileFailed(output) }
            return object
        }
    }

    private static func runCompiler(_ arguments: [String], compiler name: String = "swiftc") throws -> (Int32, String) {
        let compiler = compilerInvocation(name)
        let compile = Process()
        compile.executableURL = compiler.url
        compile.arguments = compiler.prefixArguments + arguments
        let stdout = Pipe()
        let stderr = Pipe()
        compile.standardOutput = stdout
        compile.standardError = stderr
        try compile.run()
        compile.waitUntilExit()
        let output =
            (String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            + (String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        return (compile.terminationStatus, output)
    }

    static func run(
        sourceFiles: [String], program: String, linkNodexCore: Bool = false, bridgingHeader: String? = nil
    ) throws -> String {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let mainURL = tempDirectory.appendingPathComponent("main.swift")
        try program.write(to: mainURL, atomically: true, encoding: .utf8)

        // Models.swift reads UITestBootstrap, which lives in a UIKit file the macOS harness cannot compile.
        var extraSources: [String] = []
        if sourceFiles.contains("Nodex/Models/Models.swift"), !sourceFiles.contains("Nodex/App/UITestBootstrap.swift") {
            let stub = tempDirectory.appendingPathComponent("UITestBootstrapStub.swift")
            try "enum UITestBootstrap { static let isEnabled = false }\n".write(to: stub, atomically: true, encoding: .utf8)
            extraSources = [stub.path]
        }

        let binaryURL = tempDirectory.appendingPathComponent("program")
        var linkArguments: [String] = []
        if linkNodexCore {
            let coreDirectory = try nodexCoreBuild.get()
            linkArguments = ["-I", coreDirectory.path, "-L", coreDirectory.path, "-lNodexCore"]
        }
        if let bridgingHeader {
            linkArguments += ["-import-objc-header", repoFile(bridgingHeader).path]
        }
        let (compileStatus, compileOutput) = try runCompiler(
            linkArguments
                + sourceFiles.map { $0.hasPrefix("/") ? $0 : repoFile($0).path }
                + extraSources
                + [mainURL.path, "-o", binaryURL.path]
        )
        if compileStatus != 0 {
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
