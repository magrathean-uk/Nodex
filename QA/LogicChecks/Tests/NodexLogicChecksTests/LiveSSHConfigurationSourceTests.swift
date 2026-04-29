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
            """
        )

        #expect(
            output.trimmingCharacters(in: .whitespacesAndNewlines)
                == "-NODEX_UI_TESTING|-NODEX_UI_TEST_RESET|-ApplePersistenceIgnoreState|YES|-NODEX_UI_TEST_DIRECT_KEY_IMPORT"
        )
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

            let inline = UITestKeyFixture.load(read: { key in
                [
                    "NODEX_UI_TEST_KEY_NAME": "inline-name",
                    "NODEX_UI_TEST_KEY_TEXT": " INLINE-KEY "
                ][key]
            })
            let path = UITestKeyFixture.load(read: { key in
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

    @Test
    func liveSSHConfigurationRequiresKeyFixture() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "NodexUITests/LiveSSHTestConfiguration.swift",
            ],
            program: """
            import Foundation

            let env: [String: String] = [
                "NODEX_UI_TEST_LIVE_HOST": "example.com",
                "NODEX_UI_TEST_LIVE_USERNAME": "alice",
            ]
            let config = LiveSSHTestConfiguration.load(read: { env[$0] })
            print(config == nil ? "nil" : "unexpected")
            """
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "nil")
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
            if let config = LiveSSHTestConfiguration.load(read: { env[$0] }) {
                print(config.keyName)
                print(config.keyText ?? "nil")
            } else {
                print("nil")
            }
            """
        )

        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == [fixtureURL.lastPathComponent, "FAKE-KEY"])
    }
}
