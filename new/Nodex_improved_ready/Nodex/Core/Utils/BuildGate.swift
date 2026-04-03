import Foundation

enum BuildGate {
    static let devUnlockKey = "com.nodex.devUnlock"

    static var isDevUnlocked: Bool {
        #if NO_PAYWALL
            return true
        #elseif DEV_UNLOCK
            return UserDefaults.standard.bool(forKey: devUnlockKey)
        #else
            return false
        #endif
    }
}
