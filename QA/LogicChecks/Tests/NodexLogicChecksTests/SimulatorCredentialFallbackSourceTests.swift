import Foundation
import Testing
@testable import NodexLogicChecks

struct SimulatorCredentialFallbackSourceTests {
    @Test
    func uiTestsUseInMemoryFallback() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"),
            encoding: .utf8
        )

        #expect(text.contains("SimulatorCredentialFallbackPolicy"))
        #expect(text.contains("isUITest"))
        #expect(text.contains(".inMemory"))
        #expect(text.contains(".userDefaults"))
        #expect(
            SimulatorSecretStoragePolicy.storage(for: .init(isUITest: true, hasUserDefaultsValue: false))
                == .inMemoryFallback
        )
        #expect(
            SimulatorSecretStoragePolicy.storage(for: .init(isUITest: false, hasUserDefaultsValue: true))
                == .userDefaultsFallback
        )
    }
}
