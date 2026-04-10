import Foundation
import Testing

struct LiveSSHConfigurationSourceTests {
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
