import Foundation
import Testing
@testable import NodexLogicChecks

struct SimulatorCredentialFallbackSourceTests {
    @Test
    func uiTestsUseInMemoryFallback() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")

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
