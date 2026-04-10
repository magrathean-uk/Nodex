import Foundation

struct LiveSSHTestConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let keyName: String
    let keyText: String?

    static func load(read: (String) -> String?) -> LiveSSHTestConfiguration? {
        guard
            let host = read("NODEX_UI_TEST_LIVE_HOST"),
            let username = read("NODEX_UI_TEST_LIVE_USERNAME"),
            let fixture = loadFixture(read: read)
        else {
            return nil
        }

        return LiveSSHTestConfiguration(
            host: host,
            username: username,
            name: read("NODEX_UI_TEST_LIVE_NAME") ?? host,
            port: read("NODEX_UI_TEST_LIVE_PORT") ?? "22",
            keyName: fixture.name,
            keyText: fixture.text
        )
    }

    private static func loadFixture(read: (String) -> String?) -> (name: String, text: String)? {
        if let inlineText = normalized(read("NODEX_UI_TEST_KEY_TEXT")) {
            return (
                name: normalized(read("NODEX_UI_TEST_KEY_NAME")) ?? "ui-test-key",
                text: inlineText
            )
        }

        guard let rawPath = normalized(read("NODEX_UI_TEST_KEY_PATH")) else {
            return nil
        }

        let url = URL(fileURLWithPath: rawPath)
        guard
            let text = try? String(contentsOf: url, encoding: .utf8),
            let normalizedText = normalized(text)
        else {
            return nil
        }

        return (
            name: normalized(read("NODEX_UI_TEST_KEY_NAME")) ?? url.lastPathComponent,
            text: normalizedText
        )
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
