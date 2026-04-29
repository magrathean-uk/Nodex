public struct SimulatorSecretStorageContext: Equatable, Sendable {
    public let isUITest: Bool
    public let hasUserDefaultsValue: Bool

    public init(isUITest: Bool, hasUserDefaultsValue: Bool) {
        self.isUITest = isUITest
        self.hasUserDefaultsValue = hasUserDefaultsValue
    }
}

public enum SimulatorSecretStorageBackend: Equatable, Sendable {
    case inMemoryFallback
    case userDefaultsFallback
}

public enum SimulatorSecretStoragePolicy {
    public static let warningText =
        "Simulator UserDefaults fallback stores credentials in plaintext. UI tests use in-memory fallback instead."

    public static func storage(for context: SimulatorSecretStorageContext)
        -> SimulatorSecretStorageBackend
    {
        context.isUITest ? .inMemoryFallback : .userDefaultsFallback
    }
}
