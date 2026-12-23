import Foundation
import Network
import NodexCore

extension AppViewModel {
    /// Waits before the next reconnect attempt. True when the device got a network back meanwhile, which ends
    /// the wait at once.
    func waitForRetry(_ delay: TimeInterval) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await Task.sleep(for: .seconds(delay))
                return false
            }
            group.addTask { await NetworkReturn.arrives() }
            let returned = await group.next() ?? false
            group.cancelAll()
            return returned
        }
    }
}

private enum NetworkReturn {
    /// True once the network is usable again or changed to another usable one; false when the task is cancelled.
    static func arrives() async -> Bool {
        let monitor = NWPathMonitor()
        let reports = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied)
            }
            monitor.start(queue: .global(qos: .utility))
        }
        defer { monitor.cancel() }
        var detector = NetworkReturnDetector()
        for await isUsable in reports {
            if detector.observe(isUsable: isUsable) { return true }
        }
        return false
    }
}
