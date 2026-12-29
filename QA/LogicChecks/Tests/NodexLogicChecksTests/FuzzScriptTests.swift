import Foundation
import Testing

/// Runs the two check scripts of `fuzz` with inert stand-ins for what they start: a failure must reach a caller that
/// looks at the exit status only. No fuzz target is built or run.
struct FuzzScriptTests {
    /// Runs a tool with `folder` first on the search paths of the shell and of Python.
    private static func run(
        _ tool: [String], in folder: URL, environment: [String: String] = [:], input: String = ""
    ) throws -> (status: Int32, output: String) {
        let inputFile = folder.appendingPathComponent("input.txt")
        try input.write(to: inputFile, atomically: true, encoding: .utf8)
        let handle = try FileHandle(forReadingFrom: inputFile)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tool
        process.standardInput = handle
        var values = ProcessInfo.processInfo.environment
        values["PATH"] = folder.path + ":" + (values["PATH"] ?? "/usr/bin:/bin")
        values["PYTHONPATH"] = folder.path
        values["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = values.merging(environment) { $1 }
        let (status, output, _) = try SourceHarness.finish(process, within: 60)
        return (status, output)
    }

    private static func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-fuzz-scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    private static func write(_ files: [String: String], to folder: URL) throws {
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    /// `smoke.sh` with a shell script in place of each named target.
    private static func smoke(_ targets: [String: String], only names: String) throws -> (status: Int32, output: String) {
        try withFolder { folder in
            // macOS has no taskset.
            try write(["taskset": "#!/bin/sh\nshift 2\nexec \"$@\"\n"], to: folder)
            try write(
                Dictionary(uniqueKeysWithValues: targets.map { ("bin/\($0)", "#!/bin/sh\n\($1)\n") }), to: folder)
            return try run(
                ["bash", SourceHarness.repoFile("fuzz/smoke.sh").path], in: folder,
                environment: ["FZ": folder.path, "SMOKE_SECONDS": "1", "SMOKE_TARGETS": names])
        }
    }

    private static let good = "echo '#9 DONE cov: 5 ft: 6 corp: 7/8b exec/s: 9 rss: 1Mb'"

    @Test func aSmokeRunWithoutAFaultSucceeds() throws {
        let result = try Self.smoke(
            ["openssh-key": Self.good, "nodex-parsers": Self.good], only: "openssh-key nodex-parsers")
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.contains("nodex-parsers") && result.output.contains("rc=0"), "\(result.output)")
        #expect(!result.output.contains("nodex-core-input"), "only the named targets run: \(result.output)")
    }

    /// It ends with a fault, leaves a crash file, or is not there. The bad target comes first, and the one after it still runs and gets its line.
    private static let badTargets: [String?] = [
        "exit 77",
        "for a in \"$@\"; do case $a in -artifact_prefix=*) : > \"${a#*=}crash-1\" ;; esac; done",
        nil,
    ]

    @Test(arguments: badTargets)
    func aFailedCrashedOrMissingTargetFailsTheSmokeRun(_ bad: String?) throws {
        var targets = ["nodex-parsers": Self.good]
        targets["openssh-key"] = bad
        let result = try Self.smoke(targets, only: "openssh-key nodex-parsers")
        #expect(result.status == 1, "\(result.output)")
        #expect(result.output.contains("failed or missing: openssh-key\n"), "\(result.output)")
        #expect(result.output.contains("corpus crashes"), "\(result.output)")
        #expect(result.output.contains("7/8b"), "\(result.output)")
    }

    @Test func aTargetThatTheCampaignDoesNotKnowFailsTheSmokeRun() throws {
        let result = try Self.smoke(["openssh-key": Self.good], only: "openssh-key renamed-target")
        #expect(result.status == 1)
        #expect(result.output.contains("failed or missing: renamed-target"), "\(result.output)")
        // A name that begins like a real one starts nothing.
        let similar = try Self.smoke(["openssh-key": Self.good], only: "openssh-key-v2")
        #expect(similar.status == 1 && !similar.output.contains("rc="), "\(similar.output)")
    }

    /// `kat-ref.py` with stand-ins for the two packages: the expected values are 0a0b and 0c0d.
    private static func reference(_ input: String) throws -> (status: Int32, output: String) {
        try withFolder { folder in
            let ciphers = "cryptography/hazmat/primitives/ciphers"
            try write([
                "bcrypt.py": "def kdf(*_, **__): return bytes([10, 11])\n",
                "cryptography/__init__.py": "", "cryptography/hazmat/__init__.py": "",
                "cryptography/hazmat/primitives/__init__.py": "",
                "\(ciphers)/__init__.py": """
                    class Cipher:
                        def __init__(self, *_): pass
                        def encryptor(self): return self
                        def update(self, _): return bytes([12, 13])
                    class algorithms: AES = staticmethod(lambda key: key)
                    class modes: CTR = staticmethod(lambda iv: iv)

                    """,
            ], to: folder)
            return try run(["python3", SourceHarness.repoFile("fuzz/kat-ref.py").path], in: folder, input: input)
        }
    }

    private static let bcryptRow = "bcrypt rounds=1 len=2 "
    private static let aesRow = "aes256ctr keystream "

    @Test func matchingReferenceValuesSucceed() throws {
        let result = try Self.reference(Self.bcryptRow + "0a0b\n\n" + Self.aesRow + "0c0d\n")
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.components(separatedBy: "MATCH").count == 3, "\(result.output)")
    }

    private static let badInputs: [String] = [
        "\(bcryptRow)0a0c\n\(aesRow)0c0d\n", "\(bcryptRow)0a0b\n\(aesRow)0c0e\n",
        "\(bcryptRow)error\n", "\(bcryptRow)\n", "\(aesRow)\n", "", "\n", "the target did not start\n",
    ]

    @Test(arguments: badInputs)
    func aDifferenceOrNoComparisonFails(_ input: String) throws {
        let result = try Self.reference(input)
        #expect(result.status == 1, "\(input): \(result.output)")
        #expect(result.output.contains("DIFFER want") || result.output.contains("nothing was compared"), "\(result.output)")
    }

    /// `RSAKeySupport.swift` throws this error, and the key fuzz target compiles that file without the rest of the SSH client.
    @Test func theKeySizeErrorIsDeclaredBesideTheCodeThatThrowsIt() throws {
        let app = SourceHarness.repoFile("Nodex")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        let declaring = try files.filter {
            try String(contentsOf: $0, encoding: .utf8).contains("struct UnsupportedHostKeySize")
        }
        #expect(declaring.map(\.lastPathComponent) == ["RSAKeySupport.swift"])
        #expect(try SourceHarness.text("fuzz/make-links.sh").contains("RSAKeySupport"))
        let link = SourceHarness.repoFile("QA/SSHRuntimeChecks/Sources/SSHRuntimeChecks/RSAKeySupport.swift")
        #expect(link.resolvingSymlinksInPath().path == declaring.first?.resolvingSymlinksInPath().path)
    }
}
