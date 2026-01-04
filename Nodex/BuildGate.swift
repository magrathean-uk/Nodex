import Foundation

enum BuildGate {
    static let devUnlockKey = "com.nodex.devUnlock"

    static var isDevUnlocked: Bool {
        UserDefaults.standard.bool(forKey: devUnlockKey)
    }
}
