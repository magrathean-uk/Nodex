import Foundation
import Testing

struct SimulatorCredentialFallbackSourceTests {
    @Test
    func uiTestsUseInMemoryFallback() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Models/Models.swift"
            ],
            program: """
            import Foundation

            print(KeychainHelper.SimulatorCredentialFallbackPolicy.backend(isUITest: true))
            print(KeychainHelper.SimulatorCredentialFallbackPolicy.backend(isUITest: false))
            """
        )

        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == ["inMemory", "userDefaults"])
    }
}
