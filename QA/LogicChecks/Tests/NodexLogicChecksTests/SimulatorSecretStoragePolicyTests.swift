import Testing
@testable import NodexLogicChecks

struct SimulatorSecretStoragePolicyTests {
    @Test
    func onlyUITestsUseTheInMemoryFallback() {
        #expect(SimulatorSecretStoragePolicy.storage(isUITest: true) == .inMemoryFallback)
        #expect(SimulatorSecretStoragePolicy.storage(isUITest: false) == .userDefaultsFallback)
    }

    @Test
    func warningTextExplainsRisk() {
        #expect(
            SimulatorSecretStoragePolicy.warningText.contains("plaintext")
        )
    }
}
