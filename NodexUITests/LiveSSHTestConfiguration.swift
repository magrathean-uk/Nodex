import Foundation

struct UITestLaunchConfiguration {
    let directKeyImport: Bool

    var arguments: [String] {
        var values = [
            "-NODEX_UI_TESTING",
            "-NODEX_UI_TEST_RESET",
            "-ApplePersistenceIgnoreState",
            "YES",
        ]
        if directKeyImport {
            values.append("-NODEX_UI_TEST_DIRECT_KEY_IMPORT")
        }
        return values
    }
}

struct UITestRuntimeConfigurationSource {
    static let defaultPlistPath = "/tmp/nodex-ui-test-config.plist"

    let environment: [String: String]
    let plistPath: String

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        plistPath: String = defaultPlistPath
    ) {
        self.environment = environment
        self.plistPath = plistPath
    }

    func value(forKey key: String) -> String? {
        if let value = environment[key], !value.isEmpty {
            return value
        }

        guard
            let data = FileManager.default.contents(atPath: plistPath),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: String],
            let value = dictionary[key],
            !value.isEmpty
        else {
            return nil
        }

        return value
    }
}

struct UITestKeyFixture {
    let name: String
    let text: String

    static func load(read: (String) -> String?) -> UITestKeyFixture? {
        if let inlineText = normalized(read("NODEX_UI_TEST_KEY_TEXT")) {
            return UITestKeyFixture(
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

        return UITestKeyFixture(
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

    private static func loadFixture(read: (String) -> String?) -> UITestKeyFixture? {
        UITestKeyFixture.load(read: read)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
