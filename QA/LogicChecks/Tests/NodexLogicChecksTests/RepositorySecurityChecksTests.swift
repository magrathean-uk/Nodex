import Foundation
import Testing

struct RepositorySecurityChecksTests {
    /// The files that hold private key markers on purpose, with an invented body or none, and the throwaway seeds of
    /// the parser fuzzers. The same list as in `QA/fast-checks.sh`.
    private static let keyMarkerFiles = "^(" + [
        #"Nodex/Services/SSH/Encryption/OpenSSHKeyParser\.swift"#,
        #"QA/LogicChecks/Tests/NodexLogicChecksTests/(RedactionPropertyTests|SourceRedactionChecksTests)\.swift"#,
        #"QA/SSHRuntimeChecks/Tests/SSHRuntimeChecksTests/OpenSSHKeyHeaderBoundsTests\.swift"#,
        #"fuzz/(seeds|crashes-smoke|dicts)/.*"#,
        #"fuzz/Sources/openssh-key/Harness\.swift"#,
    ].joined(separator: "|") + ")$"

    @Test
    func trackedFilesHoldNoPrivateKeys() throws {
        let matches = try gitGrep("-----BEGIN [A-Z0-9 ]*PRIVATE KEY")
        let files = Set(matches.compactMap { $0.split(separator: ":").first.map(String.init) })
        #expect(
            files.contains("Nodex/Services/SSH/Encryption/OpenSSHKeyParser.swift"),
            "git grep missed a known marker; the guard would be vacuous")
        for file in files.sorted() {
            #expect(
                file.range(of: Self.keyMarkerFiles, options: .regularExpression) != nil,
                "\(file) holds private key text")
            guard file.hasSuffix(".swift") else { continue }
            // A line of a real key has 64 characters or more; the invented bodies are shorter.
            let text = try String(contentsOf: SourceHarness.repoFile(file), encoding: .utf8)
            #expect(
                text.range(of: "[A-Za-z0-9+/]{64}", options: .regularExpression) == nil,
                "\(file) holds what looks like a line of a real key")
        }
    }

    /// Files that keep local paths for now: the decisions log is append-only.
    private static let localPathExceptions: Set<String> = ["docs/DECISIONS.md"]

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

    /// An App Store Connect key file name holds the key ID, so Markdown must not name one, with or without a folder.
    @Test
    func trackedMarkdownNamesNoAppStoreConnectKeyFiles() throws {
        let matches = try gitGrep("AuthKey_[A-Za-z0-9._-]*")
        // The invented bare name below always matches, so its absence means that the search is broken.
        #expect(
            matches.contains { $0.hasSuffix(":AuthKey_ABC123.p8") },
            "git grep missed the synthetic key name; the guard would be vacuous"
        )

        for match in matches where Self.isMarkdownMatch(match) {
            let location = match.split(separator: ":").prefix(2).joined(separator: ":")
            Issue.record("\(location) names an App Store Connect key file")
        }
    }

    @Test(arguments: [
        ("README.md:12:AuthKey_ABC123.p8", true),
        ("docs/SETUP.MD:3:AuthKey_", true),
        // Git quotes paths that hold non-ASCII characters.
        (#""docs/caf\303\251.md":7:AuthKey_ABC123.p8"#, true),
        ("Tests/Example.swift:5:AuthKey_ABC123.p8", false),
    ] as [(String, Bool)])
    func keyFileGuardCoversMarkdownOnly(match: String, isMarkdown: Bool) {
        #expect(Self.isMarkdownMatch(match) == isMarkdown)
    }

    /// Whether a `path:line:match` result comes from a Markdown file.
    private static func isMarkdownMatch(_ match: String) -> Bool {
        let path = match.split(separator: ":").first.map(String.init) ?? ""
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased().hasSuffix(".md")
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

    /// Symbols on another server than the reports leave every crash without readable frames, and nothing says so.
    @Test
    func symbolsGoToTheServerThatGetsTheCrashReports() throws {
        let telemetry = try SourceHarness.text("Nodex/App/NodexTelemetry.swift")
        let dsn = try #require(telemetry.firstMatch(of: #/crashDSN = "([^"]+)"/#)?.output.1)
        let reports = try #require(URL(string: String(dsn))?.host)
        let script = try SourceHarness.text("scripts/upload-dsyms.sh")
        let server = try #require(script.firstMatch(of: #/SENTRY_URL:-([^}]+)\}/#)?.output.1)
        #expect(String(server) == "https://\(reports)")
    }

    @Test
    func keychainSecretsUseWhenUnlockedDeviceOnlyAccessibility() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")
        #expect(text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
        #expect(!text.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
    }
}
