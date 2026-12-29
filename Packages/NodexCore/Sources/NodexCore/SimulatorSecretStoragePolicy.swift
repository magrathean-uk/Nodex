public enum SimulatorSecretStorageBackend: Equatable, Sendable {
    case inMemoryFallback
    case userDefaultsFallback
}

public enum SimulatorSecretStoragePolicy {
    public static let warningText =
        "Simulator UserDefaults fallback stores credentials in plaintext. UI tests use in-memory fallback instead."

    public static func storage(isUITest: Bool) -> SimulatorSecretStorageBackend {
        isUITest ? .inMemoryFallback : .userDefaultsFallback
    }
}
