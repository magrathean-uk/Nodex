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

    @Test
    func docsDoNotReferenceLocalCredentialPaths() throws {
        // Commit 9d7cd81 moved ARCHITECTURE.md to docs/architecture/overview.md and the
        // other top-level docs into docs/ and .github/. These files must exist, so a
        // rename fails loudly instead of silently skipping the check. Every other
        // Markdown file under docs/ and .github/ is scanned too.
        let requiredFiles = [
            "README.md",
            "docs/architecture/overview.md",
            "docs/architecture/background-alerting.md",
            "docs/architecture/ssh-command-pipeline.md",
            "docs/development/release.md",
            ".github/CONTRIBUTING.md",
            ".github/SECURITY.md",
            ".github/SUPPORT.md",
        ]
        let files = Set(requiredFiles)
            .union(markdownFiles(under: ["docs", ".github"]))
            .sorted()
        // Secrets live only in 1Password now; the retired ~/dev/creds folder (and the
        // App Store Connect / git key file names) must never be named in public docs.
        let forbidden = [
            "~/dev/creds/",
            "app-store-connect-api-",
            "AuthKey_",
            "git.key",
        ]

        for file in files {
            let text = try String(contentsOf: SourceHarness.repoFile(file), encoding: .utf8)
            for token in forbidden {
                #expect(!text.contains(token), "\(file) still references local credential path \(token)")
            }
        }
    }

    /// Repo-relative paths of every Markdown file below the given repo-relative directories.
    private func markdownFiles(under directories: [String]) -> [String] {
        var result: [String] = []
        for directory in directories {
            let root = SourceHarness.repoFile(directory)
            guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { continue }
            for case let relativePath as String in enumerator where relativePath.hasSuffix(".md") {
                result.append("\(directory)/\(relativePath)")
            }
        }
        return result
    }

    @Test
    func keychainSecretsUseWhenUnlockedDeviceOnlyAccessibility() throws {
        let text = try String(contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"), encoding: .utf8)
        #expect(text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
        #expect(!text.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
    }
}
