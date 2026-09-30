import Foundation

enum BuildGate {
    static let devUnlockKey = "com.nodex.devUnlock"

    static var isDevUnlocked: Bool {
        #if DEBUG
            if UITestBootstrap.isEnabled,
                Foundation.ProcessInfo.processInfo.arguments.contains("-NODEX_UI_TEST_STOREKIT")
            {
                return false
            }
        #endif
        #if NO_PAYWALL
            return true
        #elseif DEV_UNLOCK
            return UserDefaults.standard.bool(forKey: devUnlockKey)
        #else
            return false
        #endif
    }
}
