import Foundation

/// Raw output captured from real runtimes (see Fixtures/README.md).
enum DockerFixture {
    static func load(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
