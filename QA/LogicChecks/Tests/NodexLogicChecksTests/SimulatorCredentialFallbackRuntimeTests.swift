import Foundation
import Testing

/// Where the simulator keeps a credential that its Keychain refused: a UI test in memory, an ordinary session in
/// UserDefaults. Runs the app's own fallback code, so a reversed backend shows in what was stored.
struct SimulatorCredentialFallbackRuntimeTests {
    @Test
    func eachSessionStoresReadsAndDeletesInItsOwnBackend() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")
        let start = try #require(text.range(of: "    private static let simulatorFallbackPrefix"))
        let end = try #require(text.range(of: "\nextension KeychainHelper.KeychainError"))
        // Up to and with the closing brace of KeychainHelper.
        let fallback = text[start.lowerBound..<end.lowerBound]

        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
            import NodexCore

            enum UITestBootstrap { nonisolated(unsafe) static var isEnabled = false }

            enum KeychainHelper {
            \(fallback)

            extension KeychainHelper {
                static func session(isUITest: Bool) {
                    UITestBootstrap.isEnabled = isUITest
                    let name = isUITest ? "UI test" : "ordinary"
                    let id = UUID().uuidString
                    let key = simulatorFallbackPrefix + id
                    let defaults = UserDefaults.standard
                    defer { defaults.removeObject(forKey: key) }
                    func holders() -> String {
                        let memory = simulatorFallbackState.read(key) == nil ? "" : " memory"
                        return memory + (defaults.data(forKey: key) == nil ? "" : " defaults")
                    }

                    let secret = Data("synthetic".utf8)
                    saveSimulatorFallback(id: id, data: secret)
                    print("\\(name) saved in\\(holders())")
                    print("\\(name) reads it back: \\(readSimulatorFallback(id: id) == secret)")
                    deleteSimulatorFallback(id: id)
                    print("\\(name) left after delete:\\(holders())")

                    // A value that the other kind of session left behind stays out of reach.
                    if isUITest { defaults.set(secret, forKey: key) } else { simulatorFallbackState.save(secret, for: key) }
                    print("\\(name) reads the other backend: \\(readSimulatorFallback(id: id) != nil)")
                }
            }

            KeychainHelper.session(isUITest: true)
            KeychainHelper.session(isUITest: false)
            """,
            linkNodexCore: true
        )
        // The plaintext warning goes to standard error, which follows these lines.
        #expect(output.split(separator: "\n").prefix(8).map(String.init) == [
            "UI test saved in memory",
            "UI test reads it back: true",
            "UI test left after delete:",
            "UI test reads the other backend: false",
            "ordinary saved in defaults",
            "ordinary reads it back: true",
            "ordinary left after delete:",
            "ordinary reads the other backend: false",
        ])
    }
}
