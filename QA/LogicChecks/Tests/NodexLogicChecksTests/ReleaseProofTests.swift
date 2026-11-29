import Foundation
import Testing

struct ReleaseProofTests {
    @Test
    func localChecklistNamesTheFastProof() throws {
        let checklist = try String(
            contentsOf: SourceHarness.repoFile("QA/ReleaseSmokeChecklist.md"),
            encoding: .utf8
        )

        #expect(checklist.contains("## Release proof interface"))
        #expect(checklist.contains("swift test --package-path Packages/NodexCore"))
        #expect(checklist.contains("swift test --package-path QA/LogicChecks"))
        #expect(checklist.contains("Nodex Dev"))
        #expect(checklist.contains("Products.storekit"))
    }

    @Test
    func localFastChecksScriptExposesReleaseProofSteps() throws {
        let script = try String(
            contentsOf: SourceHarness.repoFile("QA/fast-checks.sh"),
            encoding: .utf8
        )

        #expect(script.contains("swift test -j 4 --package-path Packages/NodexCore"))
        #expect(script.contains("swift test -j 4 --package-path QA/LogicChecks"))
        #expect(script.contains("StoreKit scheme guard"))
        #expect(script.contains("Generated state and secret guard"))
    }

    @Test
    func generatedStateAndSecretsAreNotTracked() throws {
        let output = try runGit(arguments: [
            "ls-files",
            "-z",
            "--",
            ".",
            ":(exclude)Nodex/App/Resources/Products.storekit",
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
        "Nodex/App/Resources/Products.storekit",
        "Nodex/Models/Models.swift",
        "QA/fast-checks.sh",
        ".gitignore",
        "docs/environment.md",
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

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let error = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw SourceHarnessError.runFailed(error)
        }

        return output
    }
}
