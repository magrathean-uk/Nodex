import Foundation

enum BuildGate {
    static var isDevUnlocked: Bool {
#if DEV_UNLOCK || DEBUG
        return true
#else
        return false
#endif
    }
}
