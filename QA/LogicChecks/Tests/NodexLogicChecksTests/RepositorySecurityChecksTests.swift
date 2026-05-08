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
        let files = ["README.md", "ARCHITECTURE.md"]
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

    @Test
    func keychainSecretsUseWhenUnlockedDeviceOnlyAccessibility() throws {
        let text = try String(contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"), encoding: .utf8)
        #expect(text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
        #expect(!text.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
    }
}
