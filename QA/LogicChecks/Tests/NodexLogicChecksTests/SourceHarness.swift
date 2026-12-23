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

    /// Files that were split by subject. A scan that names the first file reads its parts as well, so moving
    /// a declaration between them breaks no test.
    private static let splitFiles: [String: [String]] = [
        "Nodex/App/AppViewModel+Helpers.swift": [
            "Nodex/App/AppViewModel+ServerList.swift", "Nodex/App/AppViewModel+AlertOverrides.swift",
            "Nodex/App/AppViewModel+MonitorTools.swift", "Nodex/App/AppViewModel+ShortcutCatalog.swift",
            "Nodex/App/AppViewModel+Diagnostics.swift", "Nodex/App/AppViewModel+NetworkStream.swift",
            "Nodex/App/AppViewModel+Tmux.swift", "Nodex/App/AppViewModel+SSHConfigImport.swift",
            "Nodex/App/AppViewModel+LogSearch.swift", "Nodex/App/AppViewModel+HealthChecks.swift",
        ],
        "Nodex/App/AppViewModel+Services.swift": [
            "Nodex/App/AppViewModel+Alerts.swift", "Nodex/App/AppViewModel+ServiceActions.swift",
        ],
        "Nodex/Models/Stores/Stores.swift": [
            "Nodex/Models/Stores/AlertEngine.swift", "Nodex/Models/Stores/NetworkMonitorService.swift",
        ],
        "Nodex/UI/Screens/Settings/SettingsToolsSection.swift": ["Nodex/UI/Screens/Settings/Tools"],
        "Nodex/UI/Screens/Docker/DockerView.swift": [
            "Nodex/UI/Screens/Docker/DockerContainerDetailView.swift", "Nodex/UI/Screens/Docker/DockerLogsView.swift",
        ],
        "Nodex/UI/Screens/Services/ServicesView.swift": ["Nodex/UI/Screens/Services/ServiceDetailView.swift"],
        "Nodex/UI/Common/AlertsView.swift": ["Nodex/UI/Common/ServiceJournalView.swift"],
    ]

    /// The text of a file and of its parts, or of every Swift file directly in a folder.
    static func text(_ path: String) throws -> String {
        try ([path] + (splitFiles[path] ?? [])).map { part in
            let url = repoFile(part)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
                return try String(contentsOf: url, encoding: .utf8)
            }
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
                .sorted { $0.path < $1.path }
                .map { try String(contentsOf: $0, encoding: .utf8) }
                .joined(separator: "\n")
        }
        .joined(separator: "\n")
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
