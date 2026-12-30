import Foundation
import Testing

struct LiveSSHConfigurationSourceTests {
    /// Only a run without any live setting may be skipped. One that was asked for and cannot start is an error that
    /// names the setting; the password test does not need the key.
    @Test
    func liveSSHConfigurationSkipsOnlyWithoutLiveSettings() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            func show(_ label: String, requiresKey: Bool = true, _ settings: [String: String]) {
                do {
                    let config = try LiveSSHTestConfiguration.load(requiresKey: requiresKey, read: { settings[$0] })
                    print("\\(label): \\(config.map { "runs with key \\($0.key != nil)" } ?? "skipped")")
                } catch {
                    print("\\(label): \\(error)")
                }
            }
            let host = ["NODEX_UI_TEST_LIVE_HOST": "example.com"]
            let login = host.merging(["NODEX_UI_TEST_LIVE_USERNAME": "alice"]) { $1 }
            let missing = ["NODEX_UI_TEST_KEY_PATH": "/nonexistent/key"]
            show("nothing", [:])
            show("key only", missing)
            show("no user", host)
            show("no host", ["NODEX_UI_TEST_LIVE_PASSWORD": "invented"])
            show("no key", login)
            show("wrong key path", login.merging(missing) { $1 })
            show("password", requiresKey: false, login.merging(missing) { $1 })
            show("wrong port", requiresKey: false, login.merging(["NODEX_UI_TEST_LIVE_PORT": "22a"]) { $1 })
            """
        )

        #expect(output.split(separator: "\n").map(String.init) == [
            "nothing: skipped",
            "key only: skipped",
            "no user: NODEX_UI_TEST_LIVE_USERNAME is not set",
            "no host: NODEX_UI_TEST_LIVE_HOST is not set",
            "no key: NODEX_UI_TEST_KEY_PATH or NODEX_UI_TEST_KEY_TEXT is not set",
            "wrong key path: NODEX_UI_TEST_KEY_PATH names no readable key file",
            "password: runs with key false",
            "wrong port: NODEX_UI_TEST_LIVE_PORT is not a port number",
        ])
    }

    /// A number in place of a string hides every setting of the file, which must not look like an empty one.
    @Test
    func unreadableSettingsFileIsReported() throws {
        let directory = FileManager.default.temporaryDirectory
        let good = directory.appendingPathComponent("nodex-ui-test-\(UUID().uuidString).plist")
        let bad = directory.appendingPathComponent("nodex-ui-test-\(UUID().uuidString).plist")
        defer { for url in [good, bad] { try? FileManager.default.removeItem(at: url) } }
        try PropertyListSerialization.data(
            fromPropertyList: ["NODEX_UI_TEST_LIVE_PORT": "22"], format: .xml, options: 0).write(to: good)
        try PropertyListSerialization.data(
            fromPropertyList: ["NODEX_UI_TEST_LIVE_PORT": 22], format: .xml, options: 0).write(to: bad)

        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            for path in ["\(good.path)", "\(bad.path)", "/nonexistent/settings.plist"] {
                print(UITestRuntimeConfigurationSource(environment: [:], plistPath: path).problem == nil)
            }
            """
        )
        #expect(output.split(separator: "\n").map(String.init) == ["true", "false", "true"])
    }
}
