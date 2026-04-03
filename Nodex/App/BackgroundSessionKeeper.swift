import UIKit

@MainActor
final class BackgroundSessionKeeper {
    static let shared = BackgroundSessionKeeper()

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    func begin(named name: String = "Nodex SSH Grace", onExpiration: @escaping @MainActor () -> Void) {
        end()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: name) {
            onExpiration()
            UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
            self.backgroundTaskID = .invalid
        }
    }

    func end() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
