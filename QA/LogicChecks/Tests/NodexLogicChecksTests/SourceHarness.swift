#if canImport(CryptoKit)
import CryptoKit
#endif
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

/// Works out a value once per test process and keeps it, or the error. Tests run at the same time, so one that asks
/// for a key that another is working on waits for it.
final class OncePerKey<Value: Sendable>: @unchecked Sendable {
    private final class Slot {
        let lock = NSLock()
        var result: Result<Value, any Error>?
    }

    private let lock = NSLock()
    private var slots: [String: Slot] = [:]

    func value(for key: String, make: () throws -> Value) throws -> Value {
        let slot = lock.withLock {
            let slot = slots[key] ?? Slot()
            slots[key] = slot
            return slot
        }
        return try slot.lock.withLock {
            let result = slot.result ?? Result { try make() }
            slot.result = result
            return try result.get()
        }
    }
}

struct SourceHarness {
    /// For a program that waits for something the code under test does: ends the program and names the wait when it
    /// takes too long. Add it to the program's text.
    static let waitUntil = """

        @MainActor func waitUntil(_ what: String, _ condition: @MainActor () async -> Bool) async {
            let end = Date().addingTimeInterval(30)
            while !(await condition()) {
                if Date() > end {
                    print("gave up waiting until \\(what)")
                    exit(1)
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        """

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

    /// Sources read and scanned so far. The app's files do not change while the tests run.
    private static let sources = OncePerKey<SourceScan.Source>()

    private static func source(_ path: String) throws -> SourceScan.Source {
        try sources.value(for: path) { SourceScan.Source(try read(path)) }
    }

    /// The text of a file and of its parts, or of every Swift file directly in a folder. Read once per test process.
    static func text(_ path: String) throws -> String {
        try source(path).text
    }

    /// The first declaration in `path` that starts with `start`, through its closing brace.
    static func declaration(_ start: String, in path: String) throws -> String {
        try declarations(start, in: path, limit: 1)[0]
    }

    /// The first declaration in an already extracted portion of a file.
    static func declaration(_ start: String, in path: String, text: String) throws -> String {
        guard let match = SourceScan.Source(text).declarations(start, limit: 1).first else {
            throw SourceHarnessError.compileFailed("missing \(start) in \(path)")
        }
        guard let match else {
            throw SourceHarnessError.compileFailed("unbalanced \(start) in \(path)")
        }
        return match
    }

    /// Every declaration in `path` that starts with `start`, such as the overloads of a function, each through its
    /// closing brace. There is at least one, else this throws.
    static func declarations(_ start: String, in path: String, limit: Int = .max) throws -> [String] {
        let found = try source(path).declarations(start, limit: limit).map { text in
            guard let text else { throw SourceHarnessError.compileFailed("unbalanced \(start) in \(path)") }
            return text
        }
        if found.isEmpty { throw SourceHarnessError.compileFailed("missing \(start) in \(path)") }
        return found
    }

    private static func read(_ path: String) throws -> String {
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

    /// Compiled programs and NodexCore libraries, kept beside the built test product and so gone with the build folder.
    /// A stored one is named by its key: SHA-256 over the compiler's version, the flags and the name and content of
    /// every file that goes into the build, never a temporary path. A wrong hit is worse than a miss: a test would pass
    /// or fail on code that is no longer there, while a miss only costs a compile. So what cannot be read gives no key.
    private final class BuildProduct {}
    private static let store: URL = {
        #if canImport(Darwin)
        let products = Bundle(for: BuildProduct.self).bundleURL.deletingLastPathComponent()
        #else
        let products = Bundle.main.bundleURL
        #endif
        return products.appendingPathComponent("harness-programs", isDirectory: true)
    }()

    private static let compilerVersion = OncePerKey<String>()
    private static let unkeyed = "unkeyed-"

    /// The key for a build, or nil where nothing is used again. `core` is the key of the NodexCore sources.
    private static func key(_ flags: [String], files: [URL] = [], headers: [URL] = [], core: String? = nil) -> String? {
        #if canImport(CryptoKit)
        var hash = SHA256()
        // Each list goes in with its count and each part with its length, so that two different sets differ in bytes.
        func add(_ parts: [Data]) {
            for part in [Data("\(parts.count)".utf8)] + parts {
                hash.update(data: Data("\(part.count):".utf8))
                hash.update(data: part)
            }
        }
        func contents(_ files: [URL]) throws -> [Data] {
            try files.flatMap { [Data($0.lastPathComponent.utf8), try Data(contentsOf: $0)] }
        }
        do {
            let version = try compilerVersion.value(for: "swiftc") {
                let (status, output) = try runCompiler(["--version"])
                guard status == 0 else { throw SourceHarnessError.compileFailed(output) }
                return output
            }
            add([Data(version.utf8)])
            add(flags.map { Data($0.utf8) })
            add(try contents(files))
            add(try contents(headers))
            add(core.map { [Data($0.utf8)] } ?? [])
        } catch {
            return nil
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }

    /// The bridging header, which says which one it is, then all that it may include from its folder.
    private static func headers(with header: URL) throws -> [URL] {
        try [header] + FileManager.default
            .contentsOfDirectory(at: header.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "h" }
            .sorted { $0.path < $1.path }
    }

    /// Removes, once per process, what no run has used for 14 days.
    private static let pruned: Void = {
        let entries = try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
        for entry in entries ?? [] {
            let used = try? FileManager.default.attributesOfItem(atPath: entry.path)[.modificationDate] as? Date
            if let used, used.timeIntervalSinceNow < -14 * 86_400 { try? FileManager.default.removeItem(at: entry) }
        }
    }()

    /// The stored build of `key`, marked as used now.
    private static func stored(_ key: String) -> URL? {
        _ = pruned
        let entry = store.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: entry.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: entry.path)
        return entry
    }

    /// Stores a copy of a finished build and returns the stored one, which may be another test's, or nil.
    private static func keep(_ item: URL, as key: String) -> URL? {
        let temporary = store.appendingPathComponent("new-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try? FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // Copied first and then renamed, so that neither a killed run nor a failed copy leaves half of an entry under a key.
        guard (try? FileManager.default.copyItem(at: item, to: temporary)) != nil else { return nil }
        try? FileManager.default.moveItem(at: temporary, to: store.appendingPathComponent(key))
        return stored(key)
    }

    /// NodexCore built once per test process as a static library, so app sources
    /// that import NodexCore can be compiled by `run(sourceFiles:program:linkNodexCore:)`.
    private static let nodexCoreBuild: Result<URL, any Error> = Result { try buildNodexCore(optimized: false) }
    private static let optimizedNodexCoreBuild: Result<URL, any Error> = Result { try buildNodexCore(optimized: true) }
    private static let nodexCoreKey: String? = currentNodexCoreKey()

    private static func currentNodexCoreKey() -> String? {
        (try? nodexCoreSources()).flatMap { key([], files: $0) }
    }

    private static func nodexCoreSources() throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: repoFile("Packages/NodexCore/Sources/NodexCore"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
    }

    private static func buildNodexCore(optimized: Bool) throws -> URL {
        let flags = (optimized ? ["-O", "-whole-module-optimization"] : [])
            + ["-parse-as-library", "-emit-library", "-static", "-emit-module", "-module-name", "NodexCore"]
        let coreKey = nodexCoreKey.flatMap { key(flags, core: $0) }
        if let coreKey, let entry = stored(coreKey) { return entry }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (status, output) = try runCompiler(
            flags
                + nodexCoreSources().map(\.path)
                + [
                    "-o", directory.appendingPathComponent("libNodexCore.a").path,
                    "-emit-module-path", directory.appendingPathComponent("NodexCore.swiftmodule").path,
                ]
        )
        if status != 0 {
            try? FileManager.default.removeItem(at: directory)
            throw SourceHarnessError.compileFailed(output)
        }
        // Without a key it is stored under a name that nobody asks for, to go away with the build folder all the same.
        let known = coreKey.flatMap { $0 == currentNodexCoreKey().flatMap { key(flags, core: $0) } ? $0 : nil }
        guard let entry = keep(directory, as: known ?? unkeyed + UUID().uuidString) else { return directory }
        try? FileManager.default.removeItem(at: directory)
        return entry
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

    /// Many of these run at once, so the limit is far above what one of them needs.
    static func runCompiler(
        _ arguments: [String], compiler name: String = "swiftc", within limit: TimeInterval = 600
    ) throws -> (Int32, String) {
        let compiler = compilerInvocation(name)
        let compile = Process()
        compile.executableURL = compiler.url
        compile.arguments = compiler.prefixArguments + arguments
        let (status, output, timedOut) = try finish(compile, within: limit)
        if timedOut {
            throw SourceHarnessError.compileFailed("\(name) was stopped after \(Int(limit)) seconds\n\(output)")
        }
        return (status, output)
    }

    /// Runs `process` to its end and returns what it wrote, standard output first.
    static func finish(_ process: Process, within limit: TimeInterval) throws -> (status: Int32, output: String, timedOut: Bool) {
        let result = try capture(process, within: limit)
        return (result.status, result.output + result.errors, result.timedOut)
    }

    /// Runs `process` to its end with its two outputs apart, and fails when it takes longer than `limit` seconds.
    /// `afterStart` runs while the process does, for one that waits for input.
    static func outputs(
        of process: Process, within limit: TimeInterval = 60, afterStart: () -> Void = {}
    ) throws -> (status: Int32, output: String, errors: String) {
        let result = try capture(process, within: limit, afterStart: afterStart)
        if result.timedOut {
            throw SourceHarnessError.runFailed(
                "stopped after \(Int(limit)) seconds without an end\n\(result.output)\(result.errors)")
        }
        return (result.status, result.output, result.errors)
    }

    /// The output goes to files, because a process waits for good on a full pipe that nobody reads. One that still
    /// runs after `limit` seconds is killed: `.timeLimit` only cancels the test's task, which does not end a blocking
    /// wait.
    private static func capture(
        _ process: Process, within limit: TimeInterval, afterStart: () -> Void = {}
    ) throws -> (status: Int32, output: String, errors: String, timedOut: Bool) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-source-harness-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ["stdout", "stderr"].map { directory.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        let handles = try files.map { try FileHandle(forWritingTo: $0) }
        defer { for handle in handles { try? handle.close() } }
        process.standardOutput = handles[0]
        process.standardError = handles[1]

        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        afterStart()
        let timedOut = ended.wait(timeout: .now() + limit) == .timedOut
        // One that got away from `endTree` could keep Foundation waiting on Linux, so this has an end as well.
        if timedOut {
            endTree(of: process.processIdentifier)
            _ = ended.wait(timeout: .now() + 10)
        }
        let texts = try files.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        return (process.isRunning ? SIGKILL : process.terminationStatus, texts[0], texts[1], timedOut)
    }

    /// Kills a process and all that it started, such as the frontends of a compiler, which may be in process groups of
    /// their own. Each one is stopped before its children are looked up, so that it cannot start another meanwhile.
    private static func endTree(of root: pid_t) {
        var found: Set<pid_t> = []
        var new: Set<pid_t> = [root]
        while !new.isEmpty {
            for id in new { kill(id, SIGSTOP) }
            found.formUnion(new)
            let children = (try? runningProcesses())?.filter { found.contains($0.parent) }.map(\.id) ?? []
            new = Set(children).subtracting(found)
        }
        // The group also holds those whose own parent has ended.
        if getpgid(root) == root { kill(-root, SIGKILL) }
        for id in found { kill(id, SIGKILL) }
    }

    static func runningProcesses() throws -> [(id: pid_t, parent: pid_t, command: String)] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-ww", "-o", "pid=,ppid=,args="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        try ps.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, let id = pid_t(fields[0]), let parent = pid_t(fields[1]) else { return nil }
            return (id, parent, String(fields[2]))
        }
    }

    /// Compiles `program` with the app's own `sourceFiles`, runs it and returns its output. A program that waits for
    /// something that never happens is killed after `limit` seconds, and the failure shows what it printed until then.
    /// `harnessDirectory` in the program is an empty folder for the files it makes. It goes with everything else that
    /// this makes in `parent`, however the program ends, so a program needs no cleanup of its own.
    /// `optimized` compiles like a release build, for a program that measures.
    static func run(
        sourceFiles: [String], program: String, linkNodexCore: Bool = false, bridgingHeader: String? = nil,
        optimized: Bool = false, limit: TimeInterval = 120, in parent: URL = FileManager.default.temporaryDirectory
    ) throws -> String {
        let tempDirectory = parent
            .appendingPathComponent("nodex-source-harness-\(UUID().uuidString)", isDirectory: true)
        let programDirectory = tempDirectory.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: programDirectory, withIntermediateDirectories: true)
        defer {
            // A program that ended early may have left its folder read-only.
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: programDirectory.path)
            try? FileManager.default.removeItem(at: tempDirectory)
        }

        let mainURL = tempDirectory.appendingPathComponent("main.swift")
        // Line by line, so that the last lines before a kill are in the output.
        try ("import Foundation\nsetvbuf(stdout, nil, _IOLBF, 0)\n"
            + "let harnessDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)\n" + program)
            .write(to: mainURL, atomically: true, encoding: .utf8)

        // Models.swift reads UITestBootstrap, which lives in a UIKit file the macOS harness cannot compile.
        var extraSources: [String] = []
        if sourceFiles.contains("Nodex/Models/Models.swift"), !sourceFiles.contains("Nodex/App/UITestBootstrap.swift") {
            let stub = tempDirectory.appendingPathComponent("UITestBootstrapStub.swift")
            try "enum UITestBootstrap { static let isEnabled = false }\n".write(to: stub, atomically: true, encoding: .utf8)
            extraSources = [stub.path]
        }

        let binaryURL = tempDirectory.appendingPathComponent("program")
        let flags = optimized ? ["-O", "-whole-module-optimization"] : []
        let inputs = sourceFiles.map { $0.hasPrefix("/") ? $0 : repoFile($0).path } + extraSources + [mainURL.path]
        let header = bridgingHeader.map { repoFile($0) }
        // Without the key of NodexCore, a program that links it has none either.
        func programKey(core: String?) -> String? {
            linkNodexCore && core == nil ? nil : (try? header.map(headers(with:)) ?? []).flatMap {
                key(flags, files: inputs.map { URL(fileURLWithPath: $0) }, headers: $0, core: core)
            }
        }
        let wanted = programKey(core: linkNodexCore ? nodexCoreKey : nil)

        let reused = wanted.flatMap { stored($0) }
            .map { (try? FileManager.default.copyItem(at: $0, to: binaryURL)) != nil } ?? false
        if !reused {
            var linkArguments: [String] = []
            var coreIsKnown = true
            if linkNodexCore {
                let coreDirectory = try (optimized ? optimizedNodexCoreBuild : nodexCoreBuild).get()
                linkArguments = ["-I", coreDirectory.path, "-L", coreDirectory.path, "-lNodexCore"]
                // A library without a key may hold other sources than the present ones, and so would the program.
                coreIsKnown = coreDirectory.deletingLastPathComponent().path == store.path
                    && !coreDirectory.lastPathComponent.hasPrefix(unkeyed)
            }
            if let header {
                linkArguments += ["-import-objc-header", header.path]
            }
            let (compileStatus, compileOutput) = try runCompiler(
                flags + linkArguments + inputs + ["-o", binaryURL.path])
            if compileStatus != 0 {
                throw SourceHarnessError.compileFailed(compileOutput)
            }
            // A source that somebody edited during the compile may be in the program, but not in its key.
            if let wanted, coreIsKnown, wanted == programKey(core: linkNodexCore ? currentNodexCoreKey() : nil) {
                _ = keep(binaryURL, as: wanted)
            }
        }

        let run = Process()
        run.executableURL = binaryURL
        run.arguments = [programDirectory.path]
        let (status, runOutput, timedOut) = try finish(run, within: limit)
        if timedOut {
            throw SourceHarnessError.runFailed("stopped after \(Int(limit)) seconds without an end\n\(runOutput)")
        }
        if status != 0 {
            throw SourceHarnessError.runFailed(runOutput)
        }
        return runOutput
    }
}
