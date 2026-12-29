import Foundation

struct UITestLaunchConfiguration {
    /// Wipes the saved servers, credentials and known hosts at launch.
    static let resetArgument = "-NODEX_UI_TEST_RESET"

    let directKeyImport: Bool
    /// False starts the app again with what an earlier launch of the same test saved.
    var resetsState = true

    var arguments: [String] {
        var values = ["-NODEX_UI_TESTING"]
        if resetsState { values.append(Self.resetArgument) }
        values += ["-ApplePersistenceIgnoreState", "YES"]
        if directKeyImport {
            values.append("-NODEX_UI_TEST_DIRECT_KEY_IMPORT")
        }
        return values
    }

    /// The key for the direct import. Only a launch that imports a key gets one.
    static func environment(importing key: UITestKeyFixture) -> [String: String] {
        ["NODEX_UI_TEST_KEY_NAME": key.name, "NODEX_UI_TEST_KEY_TEXT": key.text]
    }
}

/// A setting for a live run that is missing or cannot be used. Names the setting and never its value.
struct UITestConfigurationProblem: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
}

/// Reads a setting from the environment of the test runner, and otherwise from the property list.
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

    /// Set when the property list is there but holds something other than strings: then no setting in it is read.
    var problem: UITestConfigurationProblem? {
        guard FileManager.default.fileExists(atPath: plistPath) else { return nil }
        let data = FileManager.default.contents(atPath: plistPath) ?? Data()
        let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        if plist is [String: String] { return nil }
        return UITestConfigurationProblem(
            description: "\(plistPath) is not a readable property list with string values only")
    }
}

struct UITestKeyFixture {
    let name: String
    let text: String

    /// Nil without a key setting; throws when the setting names a file that holds no readable text.
    static func load(read: (String) -> String?) throws -> UITestKeyFixture? {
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
            throw UITestConfigurationProblem(description: "NODEX_UI_TEST_KEY_PATH names no readable key file")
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
    /// Every setting of a live run. One of them alone says that a live run was meant.
    static let settings = [
        "HOST", "USERNAME", "NAME", "PORT", "PASSWORD", "SUDO_SERVICE", "SUDO_PASSWORD", "USE_SAVED_SUDO",
        "REQUIRE_SUDO_PASSWORD", "TOUR",
    ].map { "NODEX_UI_TEST_LIVE_\($0)" }

    let host: String
    let username: String
    let name: String
    let port: String
    /// The key to sign in with; nil for a test that does not use one.
    let key: UITestKeyFixture?

    /// Nil only when no live setting is present, so that the caller may skip. A live run that was asked for and
    /// cannot start is an error: skipped, one wrong path would end the whole run as a success.
    static func load(requiresKey: Bool = true, read: (String) -> String?) throws -> LiveSSHTestConfiguration? {
        guard settings.contains(where: { read($0) != nil }) else { return nil }
        func required(_ setting: String) throws -> String {
            guard let value = read(setting)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                throw UITestConfigurationProblem(description: "\(setting) is not set")
            }
            return value
        }

        let host = try required("NODEX_UI_TEST_LIVE_HOST")
        let username = try required("NODEX_UI_TEST_LIVE_USERNAME")
        let port = read("NODEX_UI_TEST_LIVE_PORT") ?? "22"
        guard let number = Int(port), (1...65_535).contains(number) else {
            throw UITestConfigurationProblem(description: "NODEX_UI_TEST_LIVE_PORT is not a port number")
        }
        let key = try requiresKey ? UITestKeyFixture.load(read: read) : nil
        if requiresKey, key == nil {
            throw UITestConfigurationProblem(
                description: "NODEX_UI_TEST_KEY_PATH or NODEX_UI_TEST_KEY_TEXT is not set")
        }
        return LiveSSHTestConfiguration(
            host: host, username: username, name: read("NODEX_UI_TEST_LIVE_NAME") ?? host, port: port, key: key)
    }
}
