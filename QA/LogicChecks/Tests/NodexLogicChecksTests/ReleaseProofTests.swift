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
}
