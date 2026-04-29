import Foundation
import Testing

struct ReleaseProofTests {
    @Test
    func localChecklistNamesTheSameFastProofAsCI() throws {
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
    func ciFastChecksExposeReleaseProofSteps() throws {
        let workflow = try String(
            contentsOf: SourceHarness.repoFile(".github/workflows/fast-checks.yml"),
            encoding: .utf8
        )

        #expect(workflow.contains("name: Local release proof parity"))
        #expect(workflow.contains("name: StoreKit scheme guard"))
        #expect(workflow.contains("name: Generated state and secret guard"))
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
        let forbiddenSuffixes = [
            ".log",
            ".mobileprovision",
            ".p12",
            ".key",
            ".pem",
            ".xcuserstate",
        ]

        for path in tracked {
            #expect(!path.contains("/.build/"), "\(path) is generated SwiftPM state")
            #expect(!path.contains("/DerivedData/"), "\(path) is generated Xcode state")
            #expect(!path.contains("/xcuserdata/"), "\(path) is local Xcode state")
            #expect(!forbiddenSuffixes.contains { path.hasSuffix($0) }, "\(path) is secret or runtime output")
        }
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
