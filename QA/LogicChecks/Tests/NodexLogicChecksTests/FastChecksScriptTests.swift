import Foundation
import Testing

/// Runs the guards of `QA/fast-checks.sh` in a small repository made for the test: a guard that finds nothing to
/// check, or that cannot see what it looks for, passes in the real one as well.
struct FastChecksScriptTests {
    private static let devScheme = "Nodex.xcodeproj/xcshareddata/xcschemes/Nodex Dev.xcscheme"
    private static let scheme = "Nodex.xcodeproj/xcshareddata/xcschemes/Nodex.xcscheme"

    /// Put together here, so that this file holds no marker itself.
    private static func marker(_ kind: String) -> String { "-----BEGIN \(kind)" + "PRIVATE KEY-----\n" }

    /// What the guards say about a repository with the expected files and `changes`; nil removes a file.
    private static func guards(changes: [String: String?] = [:]) throws -> (status: Int32, output: String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-fast-checks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var files = [
            devScheme: "<Scheme></Scheme>\n",
            scheme: "<Scheme></Scheme>\n",
            "Nodex/Services/SSH/Encryption/OpenSSHKeyParser.swift": marker("OPENSSH "),
            "QA/fast-checks.sh": try SourceHarness.text("QA/fast-checks.sh"),
        ]
        for (path, content) in changes { files[path] = content }
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        for arguments in [["init", "-q"], ["add", "-f", "."]] {
            let git = try run("/usr/bin/git", arguments, in: root)
            guard git.status == 0 else { throw SourceHarnessError.runFailed(git.output) }
        }
        return try run("/bin/sh", ["QA/fast-checks.sh", "--guards-only"], in: root)
    }

    private static func run(_ tool: String, _ arguments: [String], in directory: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let (status, output, _) = try SourceHarness.finish(process, within: 60)
        return (status, output)
    }

    @Test func aCleanRepositoryPasses() throws {
        let result = try Self.guards()
        #expect(result.status == 0, "\(result.output)")
    }

    @Test func aMissingSchemeFails() throws {
        for path in [Self.devScheme, Self.scheme] {
            let result = try Self.guards(changes: [path: nil])
            #expect(result.status != 0)
            #expect(result.output.contains("Scheme file not found: \(path)"), "\(result.output)")
        }
    }

    @Test func aStoreKitConfigurationFails() throws {
        let result = try Self.guards(changes: [Self.scheme: "<StoreKitConfigurationFileReference/>\n"])
        #expect(result.status != 0)
        #expect(result.output.contains("Retired StoreKit configuration remains in Nodex"), "\(result.output)")
    }

    @Test(arguments: ["id_ed25519", "keys/id_rsa", "NodexUITests/id_ecdsa_work"])
    func aKeyFileFails(path: String) throws {
        let result = try Self.guards(changes: [path: "invented\n"])
        #expect(result.status != 0)
        #expect(result.output.contains("Tracked generated or secret files found"), "\(result.output)")
    }

    @Test(arguments: ["OPENSSH ", "RSA ", "EC ", "ENCRYPTED ", ""])
    func keyTextInAnotherFileFails(kind: String) throws {
        let result = try Self.guards(changes: ["NodexUITests/Fixture.swift": Self.marker(kind)])
        #expect(result.status != 0)
        #expect(result.output.contains("Private key text found in a tracked file"), "\(result.output)")
    }
}
