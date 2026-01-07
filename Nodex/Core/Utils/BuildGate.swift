import Foundation

enum BuildGate {
#if DEBUG || DEV_UNLOCK
    static let devUnlockKey = "com.nodex.devUnlock"

    static var isDevUnlockAvailable: Bool { true }

    static var isDevUnlocked: Bool {
        UserDefaults.standard.bool(forKey: devUnlockKey)
    }
#else
    static var isDevUnlockAvailable: Bool { false }
    static var isDevUnlocked: Bool { false }
#endif
}
