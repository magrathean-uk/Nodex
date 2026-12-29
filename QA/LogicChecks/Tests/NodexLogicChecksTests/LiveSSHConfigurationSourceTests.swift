import Foundation
import Testing

struct LiveSSHConfigurationSourceTests {
    @Test
    func uiTestSupportBuildsStableLaunchArguments() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            import Foundation

            let config = UITestLaunchConfiguration(directKeyImport: true)
            print(config.arguments.joined(separator: "|"))
            let again = UITestLaunchConfiguration(directKeyImport: false, resetsState: false)
            print(again.arguments.joined(separator: "|"))
            """
        )

        #expect(output.split(separator: "\n").map(String.init) == [
            "-NODEX_UI_TESTING|-NODEX_UI_TEST_RESET|-ApplePersistenceIgnoreState|YES|-NODEX_UI_TEST_DIRECT_KEY_IMPORT",
            "-NODEX_UI_TESTING|-ApplePersistenceIgnoreState|YES",
        ])
    }

    @Test
    func uiTestRuntimeConfigurationPrefersEnvironmentOverPlist() throws {
        let plistURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-ui-test-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: plistURL) }
        let plist = ["NODEX_VALUE": "from-plist"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL)

        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            import Foundation

            let source = UITestRuntimeConfigurationSource(
                environment: ["NODEX_VALUE": "from-env"],
                plistPath: "\(plistURL.path)"
            )
            print(source.value(forKey: "NODEX_VALUE") ?? "nil")
            """
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "from-env")
    }

    @Test
    func uiTestKeyFixtureLoadsInlineAndPathSources() throws {
        let fixtureURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-fixture-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: fixtureURL) }
        try "PATH-KEY".write(to: fixtureURL, atomically: true, encoding: .utf8)

        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            import Foundation

            let inline = try UITestKeyFixture.load(read: { key in
                [
                    "NODEX_UI_TEST_KEY_NAME": "inline-name",
                    "NODEX_UI_TEST_KEY_TEXT": " INLINE-KEY "
                ][key]
            })
            let path = try UITestKeyFixture.load(read: { key in
                [
                    "NODEX_UI_TEST_KEY_PATH": "\(fixtureURL.path)"
                ][key]
            })
            print(inline?.name ?? "nil")
            print(inline?.text ?? "nil")
            print(path?.name ?? "nil")
            print(path?.text ?? "nil")
            """
        )

        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == ["inline-name", "INLINE-KEY", fixtureURL.lastPathComponent, "PATH-KEY"])
    }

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

    @Test
    func liveSSHConfigurationLoadsFixtureTextFromPath() throws {
        let fixtureURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-fixture-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: fixtureURL) }
        try "FAKE-KEY".write(to: fixtureURL, atomically: true, encoding: .utf8)

        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            import Foundation

            let env: [String: String] = [
                "NODEX_UI_TEST_LIVE_HOST": "example.com",
                "NODEX_UI_TEST_LIVE_USERNAME": "alice",
                "NODEX_UI_TEST_KEY_PATH": "\(fixtureURL.path)",
            ]
            let config = try LiveSSHTestConfiguration.load(read: { env[$0] })
            print(config?.key?.name ?? "nil")
            print(config?.key?.text ?? "nil")
            """
        )

        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == [fixtureURL.lastPathComponent, "FAKE-KEY"])
    }

    /// The live configuration reads the key once and the launch gets that value. A key that goes missing after the
    /// check must not turn into a launch without one, and a launch that imports no key must not read one at all.
    @Test
    func keyIsReadOnceAndOnlyForLaunchesThatImportIt() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            var loads = 0
            var settings = [
                "NODEX_UI_TEST_LIVE_HOST": "example.com",
                "NODEX_UI_TEST_LIVE_USERNAME": "alice",
                "NODEX_UI_TEST_KEY_NAME": "invented",
                "NODEX_UI_TEST_KEY_TEXT": "FAKE-KEY",
            ]
            let read: (String) -> String? = { key in
                if key == "NODEX_UI_TEST_KEY_TEXT" { loads += 1 }
                return settings[key]
            }
            let live = try LiveSSHTestConfiguration.load(read: read)
            settings["NODEX_UI_TEST_KEY_TEXT"] = nil
            let environment = live?.key.map(UITestLaunchConfiguration.environment(importing:)) ?? [:]
            print(environment.sorted { $0.key < $1.key }.map { "\\($0.key)=\\($0.value)" }.joined(separator: "|"))
            print("with a key: \\(loads)")
            loads = 0
            _ = try LiveSSHTestConfiguration.load(requiresKey: false, read: read)
            print("without a key: \\(loads)")
            """
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "NODEX_UI_TEST_KEY_NAME=invented|NODEX_UI_TEST_KEY_TEXT=FAKE-KEY",
            "with a key: 1",
            "without a key: 0",
        ])

        let tests = try SourceScan.stripComments(SourceHarness.text("NodexUITests/NodexUITests.swift"))
        let importing = tests.components(separatedBy: "configuredApp(importing: XCTUnwrap(live.key))").count - 1
        #expect(importing == 4, "the four tests that sign in with a key hand over the one that was checked")
        #expect(!tests.contains("UITestKeyFixture.load("), "a launch reads the key a second time")
    }
}
