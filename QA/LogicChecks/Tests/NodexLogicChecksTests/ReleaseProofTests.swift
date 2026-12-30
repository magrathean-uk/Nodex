import Foundation
import Testing

struct ReleaseProofTests {
    @Test
    func localFastChecksScriptExposesReleaseProofSteps() throws {
        let script = try SourceHarness.text("QA/fast-checks.sh")

        let lines = script.components(separatedBy: "\n")
        for package in [
            "Packages/NodexCore", "QA/LogicChecks", "QA/SSHRuntimeChecks", "Packages/SSHHybridKEX",
            "Packages/SSHPlatformCrypto",
            "Packages/swift-nio-ssh", "Packages/magrathean-stats", "Packages/magrathean-telemetry",
        ] {
            #expect(lines.contains("swift test -j 4 --package-path \(package)"), "\(package) is not in the gate")
        }
        #expect(script.contains("Removed commerce references guard"))
        #expect(script.contains("Generated state and secret guard"))
    }

    private func runGit(arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = SourceHarness.repoRoot
        let (status, output, _) = try SourceHarness.finish(process, within: 60)
        guard status == 0 else { throw SourceHarnessError.runFailed(output) }
        return output
    }
}
