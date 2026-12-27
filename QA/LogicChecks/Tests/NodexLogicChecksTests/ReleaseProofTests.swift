import Foundation
import Testing

struct ReleaseProofTests {
    @Test
    func localChecklistNamesTheFastProof() throws {
        let checklist = try SourceHarness.text("QA/ReleaseSmokeChecklist.md")

        #expect(checklist.contains("## Release proof interface"))
        #expect(checklist.contains("swift test --package-path Packages/NodexCore"))
        #expect(checklist.contains("swift test --package-path QA/LogicChecks"))
        #expect(checklist.contains("Nodex Dev"))
        #expect(checklist.contains("available without purchase prompts"))
    }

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

    @Test
    func generatedStateAndSecretsAreNotTracked() throws {
        let output = try runGit(arguments: [
            "ls-files",
            "-z",
            "--",
            ".",
        ])
        let tracked = output.split(separator: "\0").map(String.init)
        #expect(!tracked.isEmpty, "git ls-files returned nothing; the guard would be vacuous")

        for path in tracked {
            if let reason = TrackedPathGuard.violation(for: path) {
                Issue.record("\(reason)")
            }
        }
    }

    @Test(arguments: [
        "DerivedData/foo.o",
        ".build/debug/x",
        "Packages/NodexCore/.build/x",
        "a/DerivedData/b/c.o",
        "Nodex.xcodeproj/xcuserdata/x.xcuserdatad/a.plist",
        "xcuserdata/u/a.plist",
        "Signing/dev.mobileprovision",
        "dev.mobileprovision",
        "AuthKey.p8",
        "cert.p12",
        "key.pem",
        "id.key",
        "id_ed25519",
        "keys/id_rsa",
        "keys/ID_ECDSA.pub",
        "NodexUITests/id_ed25519_work",
        ".env",
        ".env.production",
        "app/.env.local",
        "run.log",
        "UserInterfaceState.xcuserstate",
    ])
    func trackedPathMatcherRejectsGeneratedAndSecretPaths(path: String) {
        #expect(TrackedPathGuard.violation(for: path) != nil, "\(path) should be rejected")
    }

    @Test(arguments: [
        "Nodex/Models/Models.swift",
        "QA/fast-checks.sh",
        ".gitignore",
        "docs/environment.md",
        "Nodex/Models/void_rsa.swift",
        "Packages/swift-nio-ssh/Sources/Foo.swift",
    ])
    func trackedPathMatcherAcceptsOrdinaryPaths(path: String) {
        #expect(TrackedPathGuard.violation(for: path) == nil, "\(path) should be accepted")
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
