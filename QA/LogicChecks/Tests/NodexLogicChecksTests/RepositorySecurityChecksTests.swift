import Foundation
import Testing

struct RepositorySecurityChecksTests {
    @Test
    func uiTestsDoNotEmbedOpenSSHPrivateKeyBlocks() throws {
        let files = [
            "NodexUITests/NodexUITests.swift",
            "NodexUITests/MarketingScreenshotTests.swift",
        ]

        for file in files {
            let text = try String(contentsOf: SourceHarness.repoFile(file), encoding: .utf8)
            #expect(
                !text.contains("BEGIN OPENSSH PRIVATE KEY"),
                "\(file) still embeds private key material"
            )
        }
    }

    /// Files that keep local paths for now: the decisions log is append-only, and the manifests are tool output.
    private static let localPathExceptions: Set<String> = [
        "docs/DECISIONS.md",
        "artifacts/appstore-screens-2027.1.0/asc_out/asc_review.json",
        "artifacts/appstore-screens-2027.1.0/asc_out/asc_upload.json",
    ]

    @Test
    func trackedTextFilesHoldNoLocalPaths() throws {
        let matches = try gitGrep(#"(/Users|/home|/Volumes|~)/[A-Za-z0-9._-]+"#)
        // Synthetic paths in tests always match, so an empty result means that nothing was searched.
        #expect(!matches.isEmpty, "git grep found nothing; the guard would be vacuous")

        for match in matches {
            let parts = match.split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3 else {
                Issue.record("unexpected git grep output")
                continue
            }
            if Self.localPathExceptions.contains(parts[0]) { continue }
            #expect(!Self.isLocalPath(parts[2]), "\(parts[0]):\(parts[1]) names a home folder or an external volume")
        }
    }

    // The paths are put together here so that this file passes its own scan.
    @Test(arguments: [
        ("/Users/\("someone")", true),
        ("/home/\("someone")", true),
        ("/Volumes/\("Disk")", true),
        ("~/\("projects")", true),
        ("/Users/alice", false),
        ("/home/user", false),
        ("~/.ssh", false),
    ] as [(String, Bool)])
    func localPathMatcherAcceptsOnlySyntheticPaths(path: String, isLocal: Bool) {
        #expect(Self.isLocalPath(path) == isLocal)
    }

    /// Invented account names, and the standard SSH folder that the app itself mentions, are fine.
    private static func isLocalPath(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        if path.hasPrefix("~/") { return name != ".ssh" }
        if path.hasPrefix("/Volumes/") { return true }
        // A path that ends a sentence brings its full stop along.
        let account = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return !["alice", "user", "example"].contains(account)
    }

    /// `path:line:match` for every match in the tracked text files.
    private func gitGrep(_ pattern: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["grep", "--no-color", "--no-column", "-nIoE", "-e", pattern]
        process.currentDirectoryURL = SourceHarness.repoRoot
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // 1 means no match; anything higher is a failure.
        guard process.terminationStatus <= 1 else {
            throw SourceHarnessError.runFailed("git grep exited with \(process.terminationStatus)")
        }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    @Test
    func keychainSecretsUseWhenUnlockedDeviceOnlyAccessibility() throws {
        let text = try String(contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"), encoding: .utf8)
        #expect(text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
        #expect(!text.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
    }
}
