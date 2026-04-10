import Testing
@testable import NodexLogicChecks

struct SimulatorSecretStoragePolicyTests {
    @Test
    func uiTestsUseInMemoryFallbackOnly() {
        #expect(
            SimulatorSecretStoragePolicy.storage(for: .init(isUITest: true, hasUserDefaultsValue: false))
                == .inMemoryFallback
        )
    }

    @Test
    func developerSimulatorCanReuseUserDefaultsFallback() {
        #expect(
            SimulatorSecretStoragePolicy.storage(for: .init(isUITest: false, hasUserDefaultsValue: true))
                == .userDefaultsFallback
        )
    }

    @Test
    func warningTextExplainsRisk() {
        #expect(
            SimulatorSecretStoragePolicy.warningText.contains("plaintext")
        )
    }
}
