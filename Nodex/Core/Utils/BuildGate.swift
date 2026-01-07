import Foundation

enum BuildGate {
    static let devUnlockKey = "com.nodex.devUnlock"

    static var isDevUnlocked: Bool {
        #if DEBUG
            return true
        #else
            return UserDefaults.standard.bool(forKey: devUnlockKey)
        #endif
    }
}
