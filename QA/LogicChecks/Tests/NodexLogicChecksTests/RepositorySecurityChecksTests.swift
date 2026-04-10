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
}
